//! Private scratch files and folders for the runtime's local operations.

use crate::ids::random_bytes;
use std::{
    borrow::Cow,
    fs::{self, DirBuilder, File, OpenOptions},
    io,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::{Path, PathBuf},
};

pub const SUFFIX_LEN: usize = 16;

fn suffix() -> io::Result<String> {
    const ALPHABET: &[u8] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
    let mut name = String::with_capacity(SUFFIX_LEN);
    let mut bytes = [0; 32];
    while name.len() < SUFFIX_LEN {
        random_bytes(&mut bytes)?;
        // Use only complete sets of 62 to preserve uniform choices.
        for byte in bytes.into_iter().filter(|&byte| byte < 248) {
            name.push(ALPHABET[usize::from(byte) % ALPHABET.len()] as char);
            if name.len() == SUFFIX_LEN {
                break;
            }
        }
    }
    Ok(name)
}

fn create<T>(
    parent: &Path,
    prefix: &str,
    operation: impl Fn(&Path) -> io::Result<T>,
) -> io::Result<(PathBuf, T)> {
    let parent = if parent.is_absolute() {
        Cow::Borrowed(parent)
    } else {
        Cow::Owned(std::env::current_dir()?.join(parent))
    };
    for _ in 0..16 {
        let path = parent.join(format!("{prefix}{}", suffix()?));
        match operation(&path) {
            Ok(value) => return Ok((path, value)),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error),
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "could not allocate a private temporary name",
    ))
}

pub struct Directory(PathBuf);

impl Directory {
    pub fn new(prefix: &str) -> io::Result<Self> {
        Self::new_in(&std::env::temp_dir(), prefix)
    }

    pub fn new_in(parent: &Path, prefix: &str) -> io::Result<Self> {
        let (path, ()) = create(parent, prefix, |path| {
            DirBuilder::new().mode(0o700).create(path)
        })?;
        Ok(Self(path))
    }

    pub fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for Directory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

pub struct NamedFile {
    path: Option<PathBuf>,
    file: File,
}

impl NamedFile {
    pub fn new() -> io::Result<Self> {
        Self::new_in(&std::env::temp_dir())
    }

    pub fn new_in(parent: &Path) -> io::Result<Self> {
        let (path, file) = create(parent, ".tmp", |path| {
            OpenOptions::new()
                .read(true)
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(path)
        })?;
        Ok(Self {
            path: Some(path),
            file,
        })
    }

    pub fn path(&self) -> &Path {
        self.path.as_deref().expect("file has not been persisted")
    }

    pub fn file(&mut self) -> &mut File {
        &mut self.file
    }

    pub fn persist(mut self, destination: &Path) -> io::Result<()> {
        fs::rename(self.path(), destination)?;
        self.path = None;
        Ok(())
    }
}

impl Drop for NamedFile {
    fn drop(&mut self) {
        if let Some(path) = &self.path {
            let _ = fs::remove_file(path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{io::Write, os::unix::fs::PermissionsExt};

    #[test]
    fn scratch_is_private_and_removes_uncommitted_files() {
        let root = Directory::new("noon-test-").unwrap();
        assert_eq!(
            fs::metadata(root.path()).unwrap().permissions().mode() & 0o077,
            0
        );
        let file = NamedFile::new_in(root.path()).unwrap();
        let path = file.path().to_owned();
        assert_eq!(fs::metadata(&path).unwrap().permissions().mode() & 0o077, 0);
        drop(file);
        assert!(!path.exists());
        let path = root.path().to_owned();
        drop(root);
        assert!(!path.exists());
    }

    #[test]
    fn a_relative_parent_yields_absolute_paths_for_child_commands() {
        let root = tempfile::tempdir().unwrap();
        let cwd = std::env::current_dir().unwrap();
        let mut relative: PathBuf = cwd.components().skip(1).map(|_| "..").collect();
        relative.push(root.path().strip_prefix("/").unwrap());
        let file = NamedFile::new_in(&relative).unwrap();
        let folder = Directory::new_in(&relative, "noon-test-").unwrap();

        for path in [file.path(), folder.path()] {
            assert!(path.is_absolute());
            assert_eq!(
                path.parent().unwrap().canonicalize().unwrap(),
                root.path().canonicalize().unwrap(),
            );
        }
    }

    #[test]
    fn persisted_file_replaces_the_destination_and_stays_after_drop() {
        let root = Directory::new("noon-test-").unwrap();
        let destination = root.path().join("record");
        fs::write(&destination, b"previous").unwrap();
        let mut file = NamedFile::new_in(root.path()).unwrap();
        let temporary = file.path().to_owned();
        file.file().write_all(b"current").unwrap();
        file.persist(&destination).unwrap();
        assert!(!temporary.exists());
        assert_eq!(fs::read(destination).unwrap(), b"current");
    }
}
