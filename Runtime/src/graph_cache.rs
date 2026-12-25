//! Private reconstructible index files, anchored to application-data directory descriptors.
use anyhow::{bail, Result};
use serde::{de::DeserializeOwned, Serialize};
use sha2::{Digest, Sha256};
use std::{
    ffi::{CStr, CString},
    fs::{File, OpenOptions},
    io::{BufWriter, Read, Seek, SeekFrom, Write},
    os::unix::{
        fs::{OpenOptionsExt, PermissionsExt},
        io::{AsRawFd, FromRawFd},
    },
    path::Path,
    time::Instant,
};

pub const CACHE_BYTES: usize = 64 * 1024 * 1024;
const DIRECTORY: &CStr = c"graph-cache-v1";
pub struct Storage {
    parent: Result<File, String>,
}
impl Storage {
    pub fn new(data: &Path) -> Self {
        Self {
            parent: OpenOptions::new()
                .read(true)
                .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
                .open(data)
                .map_err(|e| e.to_string()),
        }
    }
    fn directory(&self) -> Result<File> {
        let parent = self
            .parent
            .as_ref()
            .map_err(|e| anyhow::anyhow!("Index data directory unavailable: {e}"))?;
        if unsafe { libc::mkdirat(parent.as_raw_fd(), DIRECTORY.as_ptr(), 0o700) } != 0 {
            let error = std::io::Error::last_os_error();
            if error.kind() != std::io::ErrorKind::AlreadyExists {
                return Err(error.into());
            }
        }
        let dir = open_at(parent, DIRECTORY, libc::O_RDONLY | libc::O_DIRECTORY)?;
        dir.set_permissions(std::fs::Permissions::from_mode(0o700))?;
        Ok(dir)
    }
    fn name(id: &str) -> CString {
        CString::new(format!("{:x}.json", Sha256::digest(id.as_bytes()))).unwrap()
    }
    pub fn load<T: DeserializeOwned>(&self, id: &str, deadline: Instant) -> Result<Option<T>> {
        let dir = self.directory()?;
        let file = match open_at(&dir, &Self::name(id), libc::O_RDONLY | libc::O_NONBLOCK) {
            Ok(file) => file,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e.into()),
        };
        let metadata = file.metadata()?;
        if !metadata.is_file() || metadata.len() > CACHE_BYTES as u64 {
            bail!("invalid index cache size/type");
        }
        let mut bytes = vec![];
        file.take((CACHE_BYTES + 1) as u64)
            .read_to_end(&mut bytes)?;
        if bytes.len() > CACHE_BYTES
            || bytes.len() < 65
            || bytes[64] != b'\n'
            || &bytes[..64] != format!("{:x}", Sha256::digest(&bytes[65..])).as_bytes()
        {
            bail!("index cache checksum/size mismatch");
        }
        check_deadline(deadline)?;
        let value = serde_json::from_slice(&bytes[65..])?;
        check_deadline(deadline)?;
        Ok(Some(value))
    }
    pub fn save(
        &self,
        id: &str,
        value: &impl Serialize,
        keep: usize,
        deadline: Instant,
    ) -> Result<()> {
        let dir = self.directory()?;
        let name = CString::new(format!("{}.tmp", crate::ids::Uuid::new_v4())).unwrap();
        let mut temporary = Temporary {
            file: open_at(&dir, &name, libc::O_RDWR | libc::O_CREAT | libc::O_EXCL)?,
            dir: &dir,
            name,
        };
        temporary
            .file
            .set_permissions(std::fs::Permissions::from_mode(0o600))?;
        temporary.file.write_all(&[b' '; 64])?;
        temporary.file.write_all(b"\n")?;
        struct Output<'a> {
            file: BufWriter<&'a mut File>,
            hash: Sha256,
            remaining: usize,
            deadline: Instant,
        }
        impl Write for Output<'_> {
            fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
                if Instant::now() >= self.deadline {
                    return Err(std::io::Error::other("index cache save timed out"));
                }
                if bytes.len() > self.remaining {
                    return Err(std::io::Error::other("index cache exceeds 64 MiB"));
                }
                self.file.write_all(bytes)?;
                self.hash.update(bytes);
                self.remaining -= bytes.len();
                Ok(bytes.len())
            }
            fn flush(&mut self) -> std::io::Result<()> {
                self.file.flush()
            }
        }
        let mut output = Output {
            file: BufWriter::with_capacity(64 * 1024, &mut temporary.file),
            hash: Sha256::new(),
            remaining: CACHE_BYTES - 65,
            deadline,
        };
        serde_json::to_writer(&mut output, value)?;
        output.flush()?;
        let checksum = format!("{:x}", output.hash.clone().finalize());
        drop(output);
        temporary.file.seek(SeekFrom::Start(0))?;
        temporary.file.write_all(checksum.as_bytes())?;
        temporary.file.sync_all()?;
        check_deadline(deadline)?;
        let target = Self::name(id);
        if unsafe {
            libc::renameat(
                dir.as_raw_fd(),
                temporary.name.as_ptr(),
                dir.as_raw_fd(),
                target.as_ptr(),
            )
        } != 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
        dir.sync_all()?;
        prune(&dir, keep, &target, deadline)?;
        Ok(())
    }
    pub fn remove(&self, id: &str) {
        if let Ok(dir) = self.directory() {
            unsafe {
                libc::unlinkat(dir.as_raw_fd(), Self::name(id).as_ptr(), 0);
            }
        }
    }
}
fn open_at(parent: &File, name: &CStr, flags: i32) -> std::io::Result<File> {
    let fd = unsafe {
        libc::openat(
            parent.as_raw_fd(),
            name.as_ptr(),
            flags | libc::O_CLOEXEC | libc::O_NOFOLLOW,
            0o600,
        )
    };
    if fd < 0 {
        Err(std::io::Error::last_os_error())
    } else {
        Ok(unsafe { File::from_raw_fd(fd) })
    }
}
struct Temporary<'a> {
    file: File,
    dir: &'a File,
    name: CString,
}
impl Drop for Temporary<'_> {
    fn drop(&mut self) {
        unsafe {
            libc::unlinkat(self.dir.as_raw_fd(), self.name.as_ptr(), 0);
        }
    }
}
fn check_deadline(deadline: Instant) -> Result<()> {
    if Instant::now() >= deadline {
        bail!("Index cache deadline exceeded");
    }
    Ok(())
}
fn prune(dir: &File, keep: usize, current: &CStr, deadline: Instant) -> Result<()> {
    struct Directory(*mut libc::DIR);
    impl Drop for Directory {
        fn drop(&mut self) {
            unsafe {
                libc::closedir(self.0);
            }
        }
    }
    // A fresh open description avoids sharing a directory seek offset with concurrent saves.
    let reader = open_at(dir, c".", libc::O_RDONLY | libc::O_DIRECTORY)?;
    use std::os::unix::io::IntoRawFd;
    let fd = reader.into_raw_fd();
    let pointer = unsafe { libc::fdopendir(fd) };
    if pointer.is_null() {
        unsafe {
            libc::close(fd);
        }
        bail!("Cannot enumerate index cache");
    }
    let stream = Directory(pointer);
    let mut files = vec![];
    loop {
        check_deadline(deadline)?;
        let entry = unsafe { libc::readdir(stream.0) };
        if entry.is_null() {
            break;
        }
        let name = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) };
        let raw = name.to_bytes();
        if raw.len() != 69 || &raw[64..] != b".json" || !raw[..64].iter().all(u8::is_ascii_hexdigit)
        {
            continue;
        }
        let mut stat = std::mem::MaybeUninit::<libc::stat>::uninit();
        if unsafe {
            libc::fstatat(
                dir.as_raw_fd(),
                name.as_ptr(),
                stat.as_mut_ptr(),
                libc::AT_SYMLINK_NOFOLLOW,
            )
        } == 0
        {
            let stat = unsafe { stat.assume_init() };
            if stat.st_mode & libc::S_IFMT == libc::S_IFREG {
                files.push(((stat.st_mtime, stat.st_mtime_nsec), name.to_owned()));
            }
        }
        if files.len() > 1024 {
            bail!("Index cache contains too many files; cleanup required");
        }
    }
    files.sort_by(|a, b| a.0.cmp(&b.0).then(a.1.cmp(&b.1)));
    let mut excess = files.len().saturating_sub(keep);
    for (_, name) in files {
        if excess == 0 {
            break;
        }
        if name.as_c_str() != current
            && unsafe { libc::unlinkat(dir.as_raw_fd(), name.as_ptr(), 0) } == 0
        {
            excess -= 1;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Serializer;
    use serde_json::json;
    use std::time::Duration;
    #[test]
    fn cache_directory_replacement_cannot_redirect_writes_or_pruning() {
        let data = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let storage = Storage::new(data.path());
        let sentinel = outside.path().join("keep.json");
        std::fs::write(&sentinel, b"untouched").unwrap();
        struct Replace<'a> {
            data: &'a Path,
            outside: &'a Path,
        }
        impl Serialize for Replace<'_> {
            fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
                std::fs::rename(
                    self.data.join("graph-cache-v1"),
                    self.data.join("original-cache"),
                )
                .unwrap();
                std::os::unix::fs::symlink(self.outside, self.data.join("graph-cache-v1")).unwrap();
                json!({"fixture":true}).serialize(serializer)
            }
        }
        storage
            .save(
                "fixture",
                &Replace {
                    data: data.path(),
                    outside: outside.path(),
                },
                8,
                Instant::now() + Duration::from_secs(2),
            )
            .unwrap();
        assert_eq!(std::fs::read(&sentinel).unwrap(), b"untouched");
        assert_eq!(std::fs::read_dir(outside.path()).unwrap().count(), 1);
        assert_eq!(
            std::fs::read_dir(data.path().join("original-cache"))
                .unwrap()
                .count(),
            1
        );
        assert!(storage
            .load::<serde_json::Value>("fixture", Instant::now() + Duration::from_secs(2))
            .is_err());
    }
    #[test]
    fn bounded_atomic_saves_preserve_the_last_cache_on_deadline_failure() {
        let data = tempfile::tempdir().unwrap();
        let storage = Storage::new(data.path());
        let deadline = || Instant::now() + Duration::from_secs(2);
        storage
            .save("fixture", &json!({"value":1}), 8, deadline())
            .unwrap();
        assert!(storage
            .save("fixture", &json!({"value":2}), 8, Instant::now())
            .is_err());
        assert_eq!(
            storage
                .load::<serde_json::Value>("fixture", deadline())
                .unwrap()
                .unwrap()["value"],
            1
        );
        assert_eq!(
            std::fs::read_dir(data.path().join("graph-cache-v1"))
                .unwrap()
                .count(),
            1
        );
        for n in 0..10 {
            storage
                .save(&format!("fixture-{n}"), &json!({"value":n}), 8, deadline())
                .unwrap();
        }
        assert_eq!(
            std::fs::read_dir(data.path().join("graph-cache-v1"))
                .unwrap()
                .count(),
            8
        );
    }
}
