//! ED0: `files.write`, the user's own save of one text file in a task's
//! workspace or a project's checkout. The first thing Noon writes in the
//! user's files, so every refusal leaves every byte and stamp as it was.
//!
//! The write is atomic and checked: the parents are opened one by one from
//! the root without following links (`O_DIRECTORY | O_NOFOLLOW`, never across
//! a mount, never `.git`, never creating a folder); every name must be stored
//! on disk byte for byte as asked (APFS ignores case and Unicode form, so
//! `readme.md` would otherwise reach `README.md`); the file on disk must hash
//! to the digest the user started from (or be absent, to create one). The new
//! bytes go to `.noon-write-<random>` in the same folder (`O_EXCL`, 0600, then
//! the file's mode), are flushed to disk, and the open original is checked
//! again before the new file takes its name. An existing file is exchanged
//! (`RENAME_SWAP`), never overwritten: the file that left the name is removed
//! only once it is proven to be the one that was checked; anything else (a
//! file someone renamed into place meanwhile) is swapped back and kept. A new
//! file is renamed in only while the name is still free (`RENAME_EXCL`).
//!
//! Not preserved: the original's other hard links (refused), extended
//! attributes, ACLs, flags, owner and creation date (the new file is the
//! user's, with the original's permission bits). A program that keeps the old
//! file open keeps writing to the old copy, which is removed.
use crate::files::{self, FileStamp};
use anyhow::{bail, Result};
use serde_json::{json, Value};
use std::{
    ffi::{CStr, CString},
    fs::File,
    io::{self, Read, Write},
    os::unix::{
        ffi::OsStrExt,
        fs::MetadataExt,
        io::{AsRawFd, FromRawFd},
    },
    path::Path,
};

/// The most bytes one write holds, and the largest file it replaces.
pub const CONTENT_LIMIT: usize = 2 * 1024 * 1024;
/// Base64 of [`CONTENT_LIMIT`] bytes.
pub const BASE64_LIMIT: usize = CONTENT_LIMIT.div_ceil(3) * 4;
/// How long one write may take, the root's Git check included.
pub const DEADLINE: std::time::Duration = std::time::Duration::from_secs(20);
/// The temporary file's name before its random token. The workspace watcher
/// never reports these names (`workspace_watch`).
pub const TEMP_PREFIX: &[u8] = b".noon-write-";
/// How long after a save its own write is not counted as the agent's (OwnWrite).
pub const OWN_WRITE_WINDOW_MS: u64 = 2000;

/// The window, or `ATLAS_FILES_WRITE_OWN_WINDOW_MS` in a debug runtime (tests).
pub fn own_write_window_ms() -> u64 {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_FILES_WRITE_OWN_WINDOW_MS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        return ms.clamp(1, 60_000);
    }
    OWN_WRITE_WINDOW_MS
}

/// One validated write.
pub struct Request {
    /// The raw relative path (checked by `files::decode_id`).
    pub raw: Vec<u8>,
    pub content: Vec<u8>,
    /// Lowercase SHA-256 hex of the content the user started from; None to
    /// create a file that must not exist.
    pub expected: Option<String>,
    /// Creation only: 0o644 (the default) or 0o755.
    pub mode: Option<u32>,
}

/// A reply that changed nothing.
pub fn refused(reason: &str, detail: impl Into<String>) -> Value {
    json!({"result":"refused","reason":reason,"detail":detail.into()})
}

fn changed(detail: &str, current: Option<(String, FileStamp)>) -> Value {
    let mut reply = refused("changed_on_disk", detail);
    if let Some((digest, stamp)) = current {
        reply["digest"] = json!(digest);
        reply["stamp"] = json!(stamp);
    }
    reply
}

/// What the content itself rules out, before any file is touched: Noon saves
/// text, at most 2 MiB.
pub fn content_problem(content: &[u8]) -> Option<Value> {
    if content.len() > CONTENT_LIMIT {
        return Some(refused(
            "read_only",
            "Noon saves files up to 2 MiB; this content is larger",
        ));
    }
    if content.contains(&0) {
        return Some(refused(
            "read_only",
            "Noon saves text only; this content holds a NUL byte",
        ));
    }
    None
}

/// Whether `text` is a digest as `files.read` reports it.
pub fn valid_digest(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Points where a caller acts during a write: `before_check` just before the
/// open original is checked again (tests change the file there),
/// `before_swap` just before the new file takes its name (the server tells
/// the task's watcher the save is the user's, OwnWrite). `data` is where the save is
/// noted until it ends (`save_notes`).
pub struct Hooks<'a> {
    pub data: Option<&'a Path>,
    pub before_check: &'a mut dyn FnMut(),
    pub before_swap: &'a mut dyn FnMut(),
}

fn last_error() -> io::Error {
    io::Error::last_os_error()
}

fn lstat_at(dir: &File, name: &CStr) -> io::Result<libc::stat> {
    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
    if unsafe {
        libc::fstatat(
            dir.as_raw_fd(),
            name.as_ptr(),
            &mut stat,
            libc::AT_SYMLINK_NOFOLLOW,
        )
    } != 0
    {
        return Err(last_error());
    }
    Ok(stat)
}

fn not_found(error: &io::Error) -> bool {
    error.raw_os_error() == Some(libc::ENOENT)
}

/// Whether folder `dir` holds an entry named exactly `name`, byte for byte.
/// A case-insensitive volume finds `README.md` when asked for `readme.md`;
/// this tells the two apart. Reads a duplicate of the descriptor, so nothing
/// is looked up by path.
fn has_exact_name(dir: &File, name: &[u8], live: &dyn Fn() -> Result<()>) -> Result<bool> {
    let fd = unsafe { libc::dup(dir.as_raw_fd()) };
    if fd < 0 {
        return Err(last_error().into());
    }
    let stream = unsafe { libc::fdopendir(fd) };
    if stream.is_null() {
        unsafe { libc::close(fd) };
        return Err(last_error().into());
    }
    struct Stream(*mut libc::DIR);
    impl Drop for Stream {
        fn drop(&mut self) {
            unsafe { libc::closedir(self.0) };
        }
    }
    let stream = Stream(stream);
    // The duplicate shares the folder's read position: start at the top.
    unsafe { libc::rewinddir(stream.0) };
    let mut seen = 0usize;
    loop {
        seen += 1;
        if seen.is_multiple_of(4096) {
            live()?;
        }
        let entry = unsafe { libc::readdir(stream.0) };
        if entry.is_null() {
            return Ok(false);
        }
        let entry_name = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) };
        if entry_name.to_bytes() == name {
            return Ok(true);
        }
    }
}

/// Reads at most `CONTENT_LIMIT + 1` bytes of an open file.
fn read_limited(file: &File) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    file.take(CONTENT_LIMIT as u64 + 1)
        .read_to_end(&mut bytes)?;
    Ok(bytes)
}

/// The digest and stamp of the regular file named `name` in `dir` now, for a
/// `changed_on_disk` reply; None when it isn't one or is over the limit.
fn current(dir: &File, name: &CStr) -> Option<(String, FileStamp)> {
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            name.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        return None;
    }
    let file = unsafe { File::from_raw_fd(fd) };
    let metadata = file.metadata().ok()?;
    if !metadata.is_file() {
        return None;
    }
    let bytes = read_limited(&file).ok()?;
    (bytes.len() <= CONTENT_LIMIT).then(|| (files::digest(&bytes), FileStamp::of(&metadata)))
}

/// Exchanges two names in one folder atomically: neither is ever missing.
fn swap(dir: &File, a: &CStr, b: &CStr) -> io::Result<()> {
    crate::platform::swap(dir, a, b)
}
/// Renames `from` to `to` only while `to` doesn't exist.
fn rename_new(dir: &File, from: &CStr, to: &CStr) -> io::Result<()> {
    crate::platform::rename_new(dir, from, to)
}

/// The temporary file while it holds only Noon's new bytes: removed when
/// dropped armed (any failure or refusal before it takes the file's name).
struct Temporary<'a> {
    dir: &'a File,
    name: CString,
    file: File,
    identity: (u64, u64),
    armed: bool,
}
impl Temporary<'_> {
    /// Removes the temporary name when it still names Noon's own new file.
    fn remove_if_ours(&self) {
        if lstat_at(self.dir, &self.name)
            .is_ok_and(|st| (st.st_dev as u64, st.st_ino) == self.identity)
        {
            unsafe { libc::unlinkat(self.dir.as_raw_fd(), self.name.as_ptr(), 0) };
        }
    }
}
impl Drop for Temporary<'_> {
    fn drop(&mut self) {
        if self.armed {
            self.remove_if_ours();
        }
    }
}

/// Whether the file can be replaced as the user: theirs, writable, not locked
/// or append-only, with no other hard links. None when it can.
fn replace_problem(st: &libc::stat) -> Option<&'static str> {
    if st.st_nlink > 1 {
        return Some("The file has other hard links; saving would separate it from them, so Noon doesn't save it");
    }
    if st.st_uid != unsafe { libc::geteuid() } || st.st_mode & 0o200 == 0 {
        return Some("The file is read-only");
    }
    #[cfg(target_os = "macos")]
    {
        let locked = libc::UF_IMMUTABLE | libc::UF_APPEND | libc::SF_IMMUTABLE | libc::SF_APPEND;
        if st.st_flags & locked != 0 {
            return Some("The file is locked");
        }
    }
    None
}

/// Writes `request` under `root` (the root's verified, canonical top level).
/// `live` fails once the deadline passed or the runtime stops; it is checked
/// until the new file takes the name, never after. Ok is a reply (`written`
/// or `refused`); an error is a failure that changed nothing at the file's
/// name (or, when it says so, kept both versions).
pub fn write_at(
    root: &Path,
    request: &Request,
    live: &dyn Fn() -> Result<()>,
    hooks: Hooks,
) -> Result<Value> {
    let cstring = |bytes: &[u8]| CString::new(bytes.to_vec());
    let Ok(root_name) = cstring(root.as_os_str().as_bytes()) else {
        bail!("Invalid folder");
    };
    let mut dir = match files::open_folder_at(None, &root_name) {
        Ok(dir) => dir,
        Err(_) => {
            return Ok(refused(
                "workspace_unavailable",
                "The folder is no longer there",
            ))
        }
    };
    let device = dir.metadata()?.dev();
    let parts: Vec<&[u8]> = request.raw.split(|b| *b == b'/').collect();
    let (leaf, parents) = parts.split_last().expect("a validated path has a part");
    if leaf.starts_with(TEMP_PREFIX) {
        return Ok(refused(
            "path_invalid",
            "Names starting with .noon-write- are Noon's own temporary files",
        ));
    }
    let shown = |end: usize| String::from_utf8_lossy(&parts[..end].join(&b'/')).into_owned();
    for (index, part) in parents.iter().enumerate() {
        live()?;
        let Ok(name) = cstring(part) else {
            return Ok(refused("path_invalid", "Invalid file name"));
        };
        let folder = shown(index + 1);
        match lstat_at(&dir, &name) {
            Err(error) if not_found(&error) => {
                return Ok(refused(
                    "in_the_way",
                    format!("The folder {folder} doesn't exist; Noon never creates folders"),
                ))
            }
            Err(error) => return Err(error.into()),
            Ok(_) => {}
        }
        if !has_exact_name(&dir, part, live)? {
            return Ok(refused(
                "case_conflict",
                format!("{folder} is stored on disk under another name (letter case or accents)"),
            ));
        }
        dir = match files::open_folder_at(Some(&dir), &name) {
            Ok(next) => next,
            Err("parent_link") => {
                return Ok(refused(
                    "in_the_way",
                    format!("{folder} is a symbolic link; Noon never writes through links"),
                ))
            }
            Err("missing") => {
                return Ok(refused(
                    "in_the_way",
                    format!("The folder {folder} doesn't exist; Noon never creates folders"),
                ))
            }
            Err("parent_not_folder") => {
                return Ok(refused("in_the_way", format!("{folder} isn't a folder")))
            }
            Err(_) => bail!("The folder {folder} can't be opened"),
        };
        if dir.metadata()?.dev() != device {
            return Ok(refused(
                "in_the_way",
                format!("{folder} is on another volume"),
            ));
        }
    }
    live()?;
    let Ok(name) = cstring(leaf) else {
        return Ok(refused("path_invalid", "Invalid file name"));
    };
    // The original, opened and checked: its stamp, mode and digest.
    let original = match lstat_at(&dir, &name) {
        Err(error) if not_found(&error) => {
            if request.expected.is_some() {
                return Ok(changed(
                    "The file was deleted or renamed since you opened it",
                    None,
                ));
            }
            None
        }
        Err(error) => return Err(error.into()),
        Ok(st) => {
            if !has_exact_name(&dir, leaf, live)? {
                return Ok(refused(
                    "case_conflict",
                    "A file whose name differs only in letter case or accents is stored here",
                ));
            }
            match st.st_mode & libc::S_IFMT {
                libc::S_IFREG => {}
                libc::S_IFLNK => {
                    return Ok(refused(
                        "read_only",
                        "This is a symbolic link; Noon never writes through links",
                    ))
                }
                libc::S_IFDIR => return Ok(refused("read_only", "This is a folder")),
                _ => return Ok(refused("read_only", "This isn't a regular file")),
            }
            let fd = unsafe {
                libc::openat(
                    dir.as_raw_fd(),
                    name.as_ptr(),
                    libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
                )
            };
            if fd < 0 {
                let error = last_error();
                if not_found(&error) {
                    return Ok(changed(
                        "The file was deleted or renamed since you opened it",
                        None,
                    ));
                }
                return Err(error.into());
            }
            let file = unsafe { File::from_raw_fd(fd) };
            let mut opened: libc::stat = unsafe { std::mem::zeroed() };
            if unsafe { libc::fstat(file.as_raw_fd(), &mut opened) } != 0 {
                return Err(last_error().into());
            }
            if opened.st_mode & libc::S_IFMT != libc::S_IFREG
                || (opened.st_dev, opened.st_ino) != (st.st_dev, st.st_ino)
            {
                return Ok(changed(
                    "The file changed while saving",
                    current(&dir, &name),
                ));
            }
            if let Some(problem) = replace_problem(&opened) {
                return Ok(refused("read_only", problem));
            }
            if opened.st_size as u64 > CONTENT_LIMIT as u64 {
                return Ok(refused(
                    "read_only",
                    "The file is larger than 2 MiB; Noon doesn't save it",
                ));
            }
            let bytes = read_limited(&file)?;
            if bytes.len() > CONTENT_LIMIT {
                return Ok(refused(
                    "read_only",
                    "The file is larger than 2 MiB; Noon doesn't save it",
                ));
            }
            let found = files::digest(&bytes);
            let stamp = FileStamp::of_stat(&opened);
            match &request.expected {
                None => {
                    return Ok(changed(
                        "A file with this name already exists",
                        Some((found, stamp)),
                    ))
                }
                Some(expected) if *expected != found => {
                    return Ok(changed(
                        "The file changed on disk since you opened it",
                        Some((found, stamp)),
                    ))
                }
                Some(_) => {}
            }
            Some((file, stamp))
        }
    };
    live()?;
    // The new bytes, under a fresh name nobody else uses.
    let token = crate::ids::Uuid::new_v4().simple().to_string();
    let mut temp_name = TEMP_PREFIX.to_vec();
    temp_name.extend_from_slice(token.as_bytes());
    let mut noted = root.to_path_buf();
    for part in parents.iter().chain([&temp_name.as_slice()]) {
        noted.push(<std::ffi::OsStr as OsStrExt>::from_bytes(part));
    }
    // Dropped last, once the temporary file has gone.
    let note = hooks
        .data
        .map(|data| {
            let replaced = request.expected.as_deref();
            crate::save_notes::Note::new(data, &noted, &request.content, replaced)
        })
        .transpose()?;
    let temp_name = CString::new(temp_name)?;
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            temp_name.as_ptr(),
            libc::O_WRONLY
                | libc::O_CREAT
                | libc::O_EXCL
                | libc::O_NOFOLLOW
                | libc::O_CLOEXEC
                | libc::O_NONBLOCK,
            0o600 as libc::c_uint,
        )
    };
    if fd < 0 {
        return Err(anyhow::Error::from(last_error())
            .context("Noon couldn't create its temporary file in that folder"));
    }
    let file = unsafe { File::from_raw_fd(fd) };
    let made = file.metadata()?;
    let mut temp = Temporary {
        dir: &dir,
        name: temp_name,
        identity: (made.dev(), made.ino()),
        file,
        armed: true,
    };
    let mode = match &original {
        Some((_, stamp)) => stamp.mode & 0o777,
        None => request.mode.unwrap_or(0o644),
    };
    (&temp.file).write_all(&request.content)?;
    if unsafe { libc::fchmod(temp.file.as_raw_fd(), mode as libc::mode_t) } != 0 {
        return Err(last_error().into());
    }
    temp.file.sync_all()?;
    live()?;
    (hooks.before_check)();
    if let Some((file, stamp)) = &original {
        // The open original must be exactly what was hashed, and still have
        // the name: a write in place or a rename in between refuses.
        let same_file = file.metadata().is_ok_and(|m| FileStamp::of(&m) == *stamp);
        let same_name = lstat_at(&dir, &name)
            .is_ok_and(|st| (st.st_dev as u64, st.st_ino) == (stamp.dev, stamp.ino));
        if !same_file || !same_name {
            drop(temp);
            return Ok(changed(
                "The file changed on disk while saving",
                current(&dir, &name),
            ));
        }
    }
    live()?;
    (hooks.before_swap)();
    live()?;
    if let Some(note) = &note {
        note.swapping()?;
    }
    // From here on the names have changed: the folder is flushed as a last
    // step, best effort, so its failure never hides what happened.
    let Some((original_file, stamp)) = original else {
        return match rename_new(&dir, &temp.name, &name) {
            Ok(()) => {
                temp.armed = false;
                let _ = dir.sync_all();
                written(&temp.file, &request.content)
            }
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                drop(temp);
                Ok(changed(
                    "A file with this name was created meanwhile",
                    current(&dir, &name),
                ))
            }
            Err(error) => Err(error.into()),
        };
    };
    swap(&dir, &temp.name, &name)?;
    // The temporary name now holds whatever had the file's name.
    temp.armed = false;
    let displaced = lstat_at(&dir, &temp.name);
    // The rename itself changes the moved file's ctime; a write changes its
    // mtime (and an in-place write between the last check and the swap is
    // all this can still catch).
    let unchanged = original_file.metadata().is_ok_and(|m| {
        let now = FileStamp::of(&m);
        FileStamp {
            ctime: stamp.ctime,
            ..now
        } == stamp
    });
    if unchanged
        && displaced
            .as_ref()
            .is_ok_and(|st| (st.st_dev as u64, st.st_ino) == (stamp.dev, stamp.ino))
    {
        // Exactly the file that was checked: removed.
        if unsafe { libc::unlinkat(dir.as_raw_fd(), temp.name.as_ptr(), 0) } != 0 {
            let error = last_error();
            let _ = dir.sync_all();
            return Err(anyhow::Error::from(error).context(format!(
                "Saved, but the previous version is still in the folder as {}",
                temp.name.to_string_lossy()
            )));
        }
        let _ = dir.sync_all();
        return written(&temp.file, &request.content);
    }
    // Someone else's file had taken the name: put it back, keep both.
    match swap(&dir, &temp.name, &name) {
        Ok(()) => {
            temp.remove_if_ours();
            let _ = dir.sync_all();
            Ok(changed(
                "The file changed on disk while saving",
                current(&dir, &name),
            ))
        }
        Err(error) => {
            let _ = dir.sync_all();
            Err(anyhow::Error::from(error).context(format!(
                "The file changed while saving; your version took its name and the other version is kept in the same folder as {}",
                temp.name.to_string_lossy()
            )))
        }
    }
}

fn written(file: &File, content: &[u8]) -> Result<Value> {
    let stamp = FileStamp::of(&file.metadata()?);
    Ok(json!({
        "result": "written",
        "digest": files::digest(content),
        "stamp": stamp,
        "size": content.len(),
        "observed_at": crate::protocol::now(),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::{symlink, PermissionsExt};

    fn fixture() -> (tempfile::TempDir, std::path::PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap().join("root");
        std::fs::create_dir(&root).unwrap();
        std::fs::create_dir(root.join("src")).unwrap();
        std::fs::write(root.join("src/a.txt"), "one\n").unwrap();
        (dir, root)
    }

    fn live() -> Result<()> {
        Ok(())
    }

    fn write(root: &Path, path: &str, content: &str, expected: Option<&str>) -> Value {
        write_with(root, path, content, expected, &mut || {}, &mut || {})
    }

    fn write_with(
        root: &Path,
        path: &str,
        content: &str,
        expected: Option<&str>,
        before_check: &mut dyn FnMut(),
        before_swap: &mut dyn FnMut(),
    ) -> Value {
        let request = Request {
            raw: path.as_bytes().to_vec(),
            content: content.as_bytes().to_vec(),
            expected: expected.map(str::to_owned),
            mode: None,
        };
        write_at(
            root,
            &request,
            &live,
            Hooks {
                data: None,
                before_check,
                before_swap,
            },
        )
        .unwrap()
    }

    fn temporaries(folder: &Path) -> Vec<String> {
        std::fs::read_dir(folder)
            .unwrap()
            .filter_map(|e| {
                let name = e.unwrap().file_name().to_string_lossy().into_owned();
                name.starts_with(".noon-write-").then_some(name)
            })
            .collect()
    }

    /// Bytes and full stamp, for "nothing changed".
    fn state(path: &Path) -> (Vec<u8>, FileStamp) {
        (
            std::fs::read(path).unwrap(),
            FileStamp::of(&std::fs::symlink_metadata(path).unwrap()),
        )
    }

    #[test]
    fn replaces_with_a_matching_digest_and_keeps_the_mode() {
        let (_dir, root) = fixture();
        let path = root.join("src/a.txt");
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        let reply = write(&root, "src/a.txt", "two\n", Some(&files::digest(b"one\n")));
        assert_eq!(reply["result"], "written", "{reply}");
        assert_eq!(reply["digest"], files::digest(b"two\n"));
        assert_eq!(std::fs::read(&path).unwrap(), b"two\n");
        let metadata = std::fs::metadata(&path).unwrap();
        assert_eq!(metadata.mode() & 0o777, 0o755);
        assert_eq!(reply["stamp"]["ino"], metadata.ino());
        assert_eq!(reply["size"], 4);
        assert!(temporaries(&root.join("src")).is_empty());
    }

    #[test]
    fn creation_needs_a_free_name_and_takes_the_requested_mode() {
        let (_dir, root) = fixture();
        let request = Request {
            raw: b"src/run.sh".to_vec(),
            content: b"#!/bin/sh\n".to_vec(),
            expected: None,
            mode: Some(0o755),
        };
        let reply = write_at(
            &root,
            &request,
            &live,
            Hooks {
                data: None,
                before_check: &mut || {},
                before_swap: &mut || {},
            },
        )
        .unwrap();
        assert_eq!(reply["result"], "written", "{reply}");
        assert_eq!(
            std::fs::metadata(root.join("src/run.sh")).unwrap().mode() & 0o777,
            0o755
        );
        // An existing file is never created over: its digest comes back.
        let before = state(&root.join("src/a.txt"));
        let reply = write(&root, "src/a.txt", "x", None);
        assert_eq!(reply["reason"], "changed_on_disk", "{reply}");
        assert_eq!(reply["digest"], files::digest(b"one\n"));
        assert_eq!(state(&root.join("src/a.txt")), before);
        // A name taken between the check and the rename is kept.
        let reply = write_with(&root, "src/new.txt", "mine", None, &mut || {}, &mut || {
            std::fs::write(root.join("src/new.txt"), "theirs").unwrap()
        });
        assert_eq!(reply["reason"], "changed_on_disk", "{reply}");
        assert_eq!(reply["digest"], files::digest(b"theirs"));
        assert_eq!(std::fs::read(root.join("src/new.txt")).unwrap(), b"theirs");
        assert!(temporaries(&root.join("src")).is_empty());
    }

    #[test]
    fn a_different_digest_or_a_missing_file_refuses_with_what_is_there() {
        let (_dir, root) = fixture();
        let path = root.join("src/a.txt");
        let before = state(&path);
        let reply = write(&root, "src/a.txt", "two\n", Some(&files::digest(b"zero\n")));
        assert_eq!(reply["reason"], "changed_on_disk", "{reply}");
        assert_eq!(reply["digest"], files::digest(b"one\n"));
        assert_eq!(reply["stamp"]["ino"], before.1.ino);
        assert_eq!(state(&path), before);
        let reply = write(&root, "src/gone.txt", "x", Some(&files::digest(b"x")));
        assert_eq!(reply["reason"], "changed_on_disk", "{reply}");
        assert!(reply.get("digest").is_none());
        assert!(!root.join("src/gone.txt").exists());
    }

    #[test]
    fn a_change_between_the_hash_and_the_rename_refuses_and_keeps_it() {
        let (_dir, root) = fixture();
        let path = root.join("src/a.txt");
        let expected = files::digest(b"one\n");
        // Written in place after it was hashed: the open file's stamp differs.
        let reply = write_with(
            &root,
            "src/a.txt",
            "mine\n",
            Some(&expected),
            &mut || {
                std::fs::OpenOptions::new()
                    .append(true)
                    .open(&path)
                    .unwrap()
                    .write_all(b"theirs\n")
                    .unwrap()
            },
            &mut || {},
        );
        assert_eq!(reply["reason"], "changed_on_disk", "{reply}");
        assert_eq!(std::fs::read(&path).unwrap(), b"one\ntheirs\n");
        assert_eq!(reply["digest"], files::digest(b"one\ntheirs\n"));
        assert!(temporaries(&root.join("src")).is_empty());
        // Replaced by a rename after the last check: swapped back, both kept.
        std::fs::write(&path, "one\n").unwrap();
        let replacement = root.join("src/replacement");
        let reply = write_with(
            &root,
            "src/a.txt",
            "mine\n",
            Some(&expected),
            &mut || {},
            &mut || {
                std::fs::write(&replacement, "renamed in\n").unwrap();
                std::fs::rename(&replacement, &path).unwrap();
            },
        );
        assert_eq!(reply["reason"], "changed_on_disk", "{reply}");
        assert_eq!(std::fs::read(&path).unwrap(), b"renamed in\n");
        assert!(temporaries(&root.join("src")).is_empty());
    }

    #[test]
    fn links_folders_and_special_files_are_never_written() {
        let (_dir, root) = fixture();
        let outside = root.parent().unwrap().join("outside");
        std::fs::create_dir(&outside).unwrap();
        std::fs::write(outside.join("secret"), "secret").unwrap();
        symlink(&outside, root.join("linked")).unwrap();
        symlink(outside.join("secret"), root.join("leaf")).unwrap();
        std::fs::write(root.join("plain"), "plain").unwrap();
        let fifo = CString::new(root.join("fifo").as_os_str().as_bytes()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
        let any = files::digest(b"secret");
        for (path, reason) in [
            ("linked/secret", "in_the_way"),
            ("leaf", "read_only"),
            ("src", "read_only"),
            ("fifo", "read_only"),
            ("plain/x", "in_the_way"),
            ("missing/x", "in_the_way"),
        ] {
            let reply = write(&root, path, "x", Some(&any));
            assert_eq!(reply["reason"], reason, "{path}: {reply}");
        }
        // Another case of an existing name is a conflict where the file
        // system folds case (macOS); on a case-sensitive one (a Linux host,
        // SH0) `SRC` is a missing folder and `src/A.txt` a missing file.
        let folds = root.join("SRC").exists();
        for (path, folded, sensitive) in [
            ("SRC/a.txt", "case_conflict", "in_the_way"),
            ("src/A.txt", "case_conflict", "changed_on_disk"),
        ] {
            let reply = write(&root, path, "x", Some(&any));
            let reason = if folds { folded } else { sensitive };
            assert_eq!(reply["reason"], reason, "{path}: {reply}");
        }
        assert!(!root.join("src/A.txt").exists() || folds);
        assert_eq!(std::fs::read(outside.join("secret")).unwrap(), b"secret");
        assert_eq!(std::fs::read(root.join("src/a.txt")).unwrap(), b"one\n");
        assert!(!root.join("missing").exists());
        assert!(temporaries(&root).is_empty() && temporaries(&root.join("src")).is_empty());
    }

    #[test]
    fn hard_links_and_read_only_files_are_refused() {
        let (_dir, root) = fixture();
        let path = root.join("src/a.txt");
        std::fs::hard_link(&path, root.join("other")).unwrap();
        let expected = files::digest(b"one\n");
        let reply = write(&root, "src/a.txt", "x", Some(&expected));
        assert_eq!(reply["reason"], "read_only", "{reply}");
        std::fs::remove_file(root.join("other")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o444)).unwrap();
        let reply = write(&root, "src/a.txt", "x", Some(&expected));
        assert_eq!(reply["reason"], "read_only", "{reply}");
        assert_eq!(std::fs::read(&path).unwrap(), b"one\n");
    }

    #[test]
    fn a_leftover_temporary_file_is_neither_followed_nor_in_the_way() {
        let (_dir, root) = fixture();
        let outside = root.parent().unwrap().join("victim");
        std::fs::write(&outside, "victim").unwrap();
        // A crashed attempt's file, and a link with the prefix.
        std::fs::write(root.join("src/.noon-write-0123"), "old attempt").unwrap();
        symlink(&outside, root.join("src/.noon-write-link")).unwrap();
        let reply = write(&root, "src/a.txt", "two\n", Some(&files::digest(b"one\n")));
        assert_eq!(reply["result"], "written", "{reply}");
        assert_eq!(std::fs::read(&outside).unwrap(), b"victim");
        assert_eq!(
            std::fs::read(root.join("src/.noon-write-0123")).unwrap(),
            b"old attempt"
        );
        // Noon's temporary names themselves are never a target.
        let reply = write(&root, "src/.noon-write-0123", "x", None);
        assert_eq!(reply["reason"], "path_invalid", "{reply}");
    }

    #[test]
    fn content_rules() {
        assert!(content_problem(b"text\n").is_none());
        assert_eq!(content_problem(b"a\0b").unwrap()["reason"], "read_only");
        assert_eq!(
            content_problem(&vec![b'a'; CONTENT_LIMIT + 1]).unwrap()["reason"],
            "read_only"
        );
        assert!(content_problem(&vec![b'a'; CONTENT_LIMIT]).is_none());
        assert!(valid_digest(&files::digest(b"")));
        assert!(!valid_digest(&files::digest(b"").to_uppercase()));
        assert!(!valid_digest("abc"));
    }

    #[test]
    fn a_stopped_write_leaves_no_temporary_file() {
        let (_dir, root) = fixture();
        let calls = std::cell::Cell::new(0);
        // Fails at the check after the temporary file is written.
        let stopping = || -> Result<()> {
            calls.set(calls.get() + 1);
            if calls.get() > 3 {
                bail!("stopping");
            }
            Ok(())
        };
        let request = Request {
            raw: b"src/a.txt".to_vec(),
            content: b"two\n".to_vec(),
            expected: Some(files::digest(b"one\n")),
            mode: None,
        };
        let result = write_at(
            &root,
            &request,
            &stopping,
            Hooks {
                data: None,
                before_check: &mut || {},
                before_swap: &mut || {},
            },
        );
        assert!(result.is_err());
        assert_eq!(std::fs::read(root.join("src/a.txt")).unwrap(), b"one\n");
        assert!(temporaries(&root.join("src")).is_empty());
    }
}
