//! Short-lived `/tmp` folders for observer sockets (macOS limits socket paths
//! to 104 bytes, so the data directory is too deep). Each folder is removed by
//! its owner's destructor; exits that skip destructors remove registered
//! folders first, and a runtime start sweeps folders whose socket is dead.
use anyhow::Result;
use std::{
    fs,
    os::unix::{fs::MetadataExt, net::UnixDatagram},
    path::{Path, PathBuf},
    sync::Mutex,
    time::{Duration, SystemTime},
};

const ROOT: &str = "/tmp";
/// Prefix and the socket each kind of folder binds.
const KINDS: [(&str, &str); 4] = [
    ("atlas-git-", "trace.sock"),
    ("atlas-hooks-", "events.sock"),
    ("atlas-codex-", "events.sock"),
    ("atlas-task-", "alive.sock"),
];
/// A folder is created and its socket bound within microseconds; anything
/// younger than this is left alone so a sweep never races its creation.
const MINIMUM_AGE: Duration = Duration::from_secs(60);

static LIVE: Mutex<Vec<PathBuf>> = Mutex::new(Vec::new());

/// A private `/tmp` folder, removed on drop and on `exit`.
pub struct Folder(Option<tempfile::TempDir>);
impl Folder {
    pub fn create(prefix: &str) -> Result<Self> {
        debug_assert!(KINDS.iter().any(|(kind, _)| *kind == prefix));
        Self::made(tempfile::Builder::new().prefix(prefix).tempdir_in(ROOT)?)
    }
    /// One in the user's temporary folder, for files without a socket: a sweep
    /// doesn't know it, only its owner and `exit` remove it.
    pub fn in_temp(prefix: &str) -> Result<Self> {
        Self::made(tempfile::Builder::new().prefix(prefix).tempdir()?)
    }
    fn made(directory: tempfile::TempDir) -> Result<Self> {
        if let Ok(mut live) = LIVE.lock() {
            live.push(directory.path().to_owned());
        }
        Ok(Self(Some(directory)))
    }
    pub fn path(&self) -> &Path {
        self.0
            .as_ref()
            .expect("folder is present until drop")
            .path()
    }
}
impl Drop for Folder {
    fn drop(&mut self) {
        if let Some(directory) = self.0.take() {
            if let Ok(mut live) = LIVE.lock() {
                live.retain(|path| path != directory.path());
            }
            let _ = directory.close();
        }
    }
}

/// Remove this process's folders, then exit. For exits that skip destructors.
pub fn exit(code: i32) -> ! {
    // A poisoned or contended lock must not block an exit that frees descriptors.
    if let Ok(live) = LIVE.try_lock() {
        for path in live.iter() {
            let _ = fs::remove_dir_all(path);
        }
    }
    std::process::exit(code)
}

/// Remove folders left by processes that ended without their destructors (a
/// killed supervisor, a crash). Only this user's folders of the known kinds
/// whose socket no longer has a listener are removed. Returns how many.
pub fn sweep() -> usize {
    sweep_in(Path::new(ROOT), MINIMUM_AGE)
}

fn sweep_in(root: &Path, minimum_age: Duration) -> usize {
    let Ok(entries) = fs::read_dir(root) else {
        return 0;
    };
    let uid = unsafe { libc::getuid() };
    let now = SystemTime::now();
    let mut removed = 0;
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name) = name.to_str() else { continue };
        let Some((_, socket)) = KINDS.iter().find(|(prefix, _)| {
            name.strip_prefix(prefix).is_some_and(|suffix| {
                !suffix.is_empty()
                    && suffix.len() <= 16
                    && suffix.bytes().all(|b| b.is_ascii_alphanumeric())
            })
        }) else {
            continue;
        };
        let path = entry.path();
        let Ok(metadata) = fs::symlink_metadata(&path) else {
            continue;
        };
        let old = metadata
            .modified()
            .ok()
            .and_then(|modified| now.duration_since(modified).ok())
            .is_some_and(|age| age >= minimum_age);
        if !metadata.is_dir() || metadata.uid() != uid || metadata.mode() & 0o077 != 0 || !old {
            continue;
        }
        if listening(&path.join(socket)) {
            continue;
        }
        // remove_dir_all never follows symbolic links out of the folder.
        if fs::remove_dir_all(&path).is_ok() {
            removed += 1;
        }
    }
    removed
}

/// Whether a datagram socket at `path` still has a receiver. A missing file or
/// a socket whose process ended refuses the connection.
fn listening(path: &Path) -> bool {
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.file_type().is_symlink() => return true,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return false,
        Err(_) => return true,
        Ok(_) => {}
    }
    let Ok(probe) = UnixDatagram::unbound() else {
        return true;
    };
    match probe.connect(path) {
        Ok(()) => true,
        Err(error) => !matches!(
            error.raw_os_error(),
            Some(libc::ECONNREFUSED) | Some(libc::ENOENT)
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn folder(root: &Path, name: &str) -> PathBuf {
        let path = root.join(name);
        fs::create_dir(&path).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o700)).unwrap();
        path
    }

    #[test]
    fn sweep_removes_only_dead_folders_of_known_kinds() {
        // A short root keeps socket paths under the platform limit.
        let root = tempfile::Builder::new()
            .prefix("ptmp")
            .tempdir_in("/tmp")
            .unwrap();
        let root = root.path();
        let dead = folder(root, "atlas-git-dead01");
        drop(UnixDatagram::bind(dead.join("trace.sock")).unwrap());
        let live = folder(root, "atlas-hooks-live01");
        let _listener = UnixDatagram::bind(live.join("events.sock")).unwrap();
        fs::create_dir(live.join("hooks")).unwrap();
        let missing = folder(root, "atlas-codex-gone01");
        let unrelated = folder(root, "atlas-review-build");
        let shared = folder(root, "atlas-git-open01");
        fs::set_permissions(&shared, fs::Permissions::from_mode(0o755)).unwrap();
        let outside = tempfile::tempdir().unwrap();
        fs::write(outside.path().join("keep"), b"keep").unwrap();
        let linked = folder(root, "atlas-git-link01");
        std::os::unix::fs::symlink(outside.path(), linked.join("escape")).unwrap();

        assert_eq!(sweep_in(root, Duration::ZERO), 3);
        assert!(!dead.exists() && !missing.exists() && !linked.exists());
        assert!(live.join("hooks").exists());
        assert!(unrelated.exists() && shared.exists());
        assert_eq!(fs::read(outside.path().join("keep")).unwrap(), b"keep");
    }

    #[test]
    fn young_folders_are_left_for_their_creator() {
        let root = tempfile::Builder::new()
            .prefix("ptmp")
            .tempdir_in("/tmp")
            .unwrap();
        let young = folder(root.path(), "atlas-git-young1");
        assert_eq!(sweep_in(root.path(), Duration::from_secs(60)), 0);
        assert!(young.exists());
    }

    #[test]
    fn folders_are_removed_on_drop_and_listed_until_then() {
        let folder = Folder::create("atlas-codex-").unwrap();
        let path = folder.path().to_owned();
        assert!(LIVE.lock().unwrap().contains(&path));
        drop(folder);
        assert!(!path.exists());
        assert!(!LIVE.lock().unwrap().contains(&path));
    }
}
