//! Historical filesystem bindings. A path or a Git OID alone is not repository ownership.
//! These records are private, additive schema-5 metadata; unavailable evidence is never
//! replaced by whatever happens to occupy the path today.
use crate::{database::Session, review::GitReader};
use anyhow::{bail, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::{
    fs,
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

const LIMIT: usize = 16 * 1024;
/// How long workspace creation and launch wait for the project's operation
/// lock (PF1). Tasks started together queue for it behind each checkout, and
/// a large repository's checkout takes seconds to tens of seconds (SK2b: the
/// former 40 s failed 3 of 8 tasks started at once on 100,000 files). The
/// runtime's preparation deadline doesn't count this wait
/// (`PREPARATION_QUEUE_LIMIT`, then 45 s once the lock is held), so a queued
/// task still fails at the lock, never partway through a checkout.
pub const PREPARATION_LOCK_WAIT: Duration = Duration::from_secs(600);
/// The runtime's limit for a preparation still waiting for the lock: past the
/// wait, so the creator fails at the lock with its own message first.
pub const PREPARATION_QUEUE_LIMIT: Duration = Duration::from_secs(630);
/// What a lock wait that was stopped returns (its caller recognizes it).
pub const STOPPED_WAITING: &str = "stopped while waiting for the project's lock";
/// What a task says when its turn for the lock never came.
pub const WAITED_TOO_LONG: &str = "Waited more than 10 minutes for the project's lock (other tasks' workspaces, a merge or a cleanup)";

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Directory {
    path: PathBuf,
    device: u64,
    inode: u64,
}
impl Directory {
    fn capture(path: &Path) -> Result<Self> {
        let path = path
            .canonicalize()
            .context("Repository directory is unavailable")?;
        let meta = fs::metadata(&path)?;
        if !meta.is_dir() {
            bail!("Repository identity requires a directory");
        }
        Ok(Self {
            path,
            device: meta.dev(),
            inode: meta.ino(),
        })
    }
    /// The directory at the path is still this one: the same inode at the same
    /// canonical path. The device number is kept as information only: macOS
    /// numbers a volume when it mounts it, so the same folder's number can
    /// change after a restart or an update (RID1: every project read as
    /// replaced). A replacement at the path, a moved or restored folder, has
    /// another inode.
    fn validate(&self) -> Result<()> {
        let current = Self::capture(&self.path)?;
        if !self.path.is_absolute() || current.path != self.path || current.inode != self.inode {
            bail!("Repository identity changed at {}; retain the original repository and add a replacement at a new location", self.path.display());
        }
        Ok(())
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Repository {
    version: u32,
    root: Directory,
    common: Directory,
}
impl Repository {
    pub fn capture(root: &Path, common: &Path) -> Result<Self> {
        let value = Self {
            version: 1,
            root: Directory::capture(root)?,
            common: Directory::capture(common)?,
        };
        value.validate()?;
        Ok(value)
    }
    pub fn root(&self) -> &Path {
        &self.root.path
    }
    pub fn common(&self) -> &Path {
        &self.common.path
    }
    /// RID1: whether ISO identities name this binding's root and common Git
    /// directory: the same paths and inodes, whatever their volume's device
    /// number (it can change after a restart).
    pub fn agrees(
        &self,
        root: &iso_code::restricted::DirectoryIdentity,
        common: &iso_code::restricted::DirectoryIdentity,
    ) -> bool {
        root.path == self.root.path
            && root.inode == self.root.inode
            && common.path == self.common.path
            && common.inode == self.common.inode
    }
    /// The recorded common Git directory, as ISO's identity type.
    pub fn common_identity(&self) -> iso_code::restricted::DirectoryIdentity {
        iso_code::restricted::DirectoryIdentity {
            path: self.common.path.clone(),
            device: self.common.device,
            inode: self.common.inode,
            extra: Default::default(),
        }
    }
    /// Check a historical binding without recapturing today's filesystem.
    pub fn validate_metadata(&self) -> Result<()> {
        if self.version != 1 {
            bail!("Unsupported repository identity version; binding retained");
        }
        if !self.root.path.is_absolute() || !self.common.path.is_absolute() {
            bail!("Repository identity requires absolute historical paths; binding retained");
        }
        Ok(())
    }
    pub fn validate(&self) -> Result<()> {
        self.validate_until(Instant::now() + Duration::from_secs(10))
    }
    pub fn validate_until(&self, deadline: Instant) -> Result<()> {
        // Do not invoke Git or write a lock in an unverified replacement.
        self.validate_directories()?;
        let reader = GitReader::until(self.root(), deadline)?;
        crate::review::verify_identity(&reader, self.common())?;
        self.validate_directories()?;
        Ok(())
    }
    pub fn validate_directories(&self) -> Result<()> {
        if self.version != 1 {
            bail!("Unsupported repository identity version; binding retained");
        }
        self.root.validate()?;
        self.common.validate()?;
        Ok(())
    }
    pub fn validate_lock(&self) -> Result<(), iso_code::error::WorktreeError> {
        self.validate_directories().map_err(|error| {
            std::io::Error::new(std::io::ErrorKind::InvalidData, format!("{error:#}")).into()
        })
    }
    pub fn locked(&self) -> Result<iso_code::lock::StateLock> {
        self.locked_within(Duration::from_secs(5))
    }
    /// Waits up to `timeout` for the project's operation lock: tasks started
    /// together queue behind each checkout (PF1).
    pub fn locked_within(&self, timeout: Duration) -> Result<iso_code::lock::StateLock> {
        self.locked_unless(timeout, || false)
    }

    /// SK2b: `locked_within`, giving up as soon as `stop` says so (a task
    /// stopped while its turn hasn't come). Each attempt is at most 250 ms,
    /// so a stop is seen within about that; iso-code's own back-off isn't
    /// waited out. `None` when stopped.
    pub fn locked_unless(
        &self,
        timeout: Duration,
        stop: impl Fn() -> bool,
    ) -> Result<iso_code::lock::StateLock> {
        self.locked_in_turn(timeout, || false, stop)
    }

    /// #187: `locked_unless`, not trying while `hold` says that others go first.
    pub fn locked_in_turn(
        &self,
        timeout: Duration,
        hold: impl Fn() -> bool,
        stop: impl Fn() -> bool,
    ) -> Result<iso_code::lock::StateLock> {
        self.validate()?;
        let start = Instant::now();
        // iso-code gives up after 15 attempts (about 8 s of back-off) whatever
        // the timeout, so contention is retried here until `timeout`.
        let lock = loop {
            if stop() {
                bail!(STOPPED_WAITING);
            }
            if hold() && start.elapsed() < timeout {
                crate::inspection::check_cancelled()?;
                std::thread::sleep(Duration::from_millis(5));
                continue;
            }
            // Short tries: iso-code doubles its pause at each one, and a lock let
            // go meanwhile would stay unused for that long.
            let left = timeout
                .saturating_sub(start.elapsed())
                .min(Duration::from_millis(30));
            match operation_lock(self.common(), left.as_millis().max(1) as u64, || {
                self.validate_lock()
            }) {
                Err(iso_code::WorktreeError::StateLockContention { .. })
                    if start.elapsed() < timeout =>
                {
                    crate::inspection::check_cancelled()?;
                }
                Err(iso_code::WorktreeError::StateLockContention { .. }) => {
                    return Err(iso_code::WorktreeError::StateLockContention {
                        timeout_ms: timeout.as_millis() as u64,
                    }
                    .into())
                }
                other => break other?,
            }
        };
        self.validate()?;
        Ok(lock)
    }
}

/// The operation lock of the repository whose Git folder is `common`. NL7: the file goes
/// with the repository's last workspace (`workspace_discard::forget_repository`), so
/// whoever had it open just then finds it gone or replaced, and takes the new one.
pub fn operation_lock(
    common: &Path,
    timeout_ms: u64,
    validate: impl Fn() -> Result<(), iso_code::WorktreeError>,
) -> Result<iso_code::lock::StateLock, iso_code::WorktreeError> {
    use std::io::ErrorKind::{InvalidData, NotFound};
    let path = common.join("atlas-operation.lock");
    let mut tries = 0;
    loop {
        match iso_code::lock::StateLock::acquire_existing_checked(&path, timeout_ms, &validate) {
            Err(iso_code::WorktreeError::Io(error))
                if tries < 5
                    && matches!(error.kind(), NotFound | InvalidData)
                    && common.is_dir()
                    && validate().is_ok() =>
            {
                tries += 1;
                std::thread::sleep(Duration::from_millis(20));
            }
            other => return other,
        }
    }
}

pub fn decode<T: serde::de::DeserializeOwned>(text: &str) -> Result<T> {
    if text.len() > LIMIT {
        bail!("Repository identity exceeds its size limit; binding retained");
    }
    serde_json::from_str(text).context("Repository identity is invalid; binding retained")
}
pub fn load(conn: &Connection, project: &str) -> Result<Repository> {
    let value = load_record(conn, project)?;
    value.validate()?;
    Ok(value)
}
/// Decode the historical binding without running Git on the control loop.
/// Inspection workers must validate before accessing any repository evidence.
pub fn load_record(conn: &Connection, project: &str) -> Result<Repository> {
    let key = format!("repository_identity:{project}");
    let length: Option<i64> = conn
        .query_row(
            "SELECT length(CAST(value AS BLOB)) FROM metadata WHERE key=?1",
            [&key],
            |r| r.get(0),
        )
        .optional()?;
    match length {
        None => bail!("Confirm this project’s folder before starting a task or merging. This project was added with an older version of Noon. Choose Confirm project folder, then select its original Git folder. Your tasks and files are kept."),
        Some(n) if n < 0 || n > LIMIT as i64 => bail!("Repository identity exceeds its size limit; binding retained"),
        _ => {}
    }
    let text: String = conn.query_row("SELECT value FROM metadata WHERE key=?1", [&key], |r| {
        r.get(0)
    })?;
    let value: Repository = decode(&text)?;
    let (root, common): (String, String) = conn.query_row(
        "SELECT path,common_dir FROM projects WHERE id=?1",
        [project],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    if value.root() != Path::new(&root) || value.common() != Path::new(&common) {
        bail!("Repository identity contradicts the registered project; binding retained");
    }
    Ok(value)
}

/// Explicit Add Project is the only legacy binding action. Aliases select the existing
/// common repository but never replace its stored registered root.
pub fn register(
    conn: &Connection,
    root: &Path,
    common: &Path,
    sessions: &[Session],
) -> Result<String> {
    let tx = conn.unchecked_transaction()?;
    let existing: Option<(String, String)> = tx
        .query_row(
            "SELECT id,path FROM projects WHERE common_dir=?1",
            [common.to_string_lossy()],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let (id, binding) = if let Some((id, stored_root)) = existing {
        let present: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM metadata WHERE key=?1)",
            [format!("repository_identity:{id}")],
            |r| r.get(0),
        )?;
        if present {
            load(&tx, &id)?;
            return Ok(id);
        }
        let binding = Repository::capture(Path::new(&stored_root), common)?;
        for session in sessions.iter().filter(|s| s.project_id == id) {
            if Path::new(&session.workspace).exists() {
                let workspace = Worktree::capture(
                    &binding,
                    Path::new(&session.workspace),
                    &format!("refs/heads/{}", session.branch),
                )?;
                workspace.validate(&binding)?;
                crate::review::owned_workspace(
                    session,
                    common,
                    Instant::now() + Duration::from_secs(15),
                )?;
            } else if let Some(base) = &session.base_commit {
                crate::review::validate_oid(base)?;
                let reader =
                    GitReader::until(binding.root(), Instant::now() + Duration::from_secs(10))?;
                if reader.text(&["cat-file", "-t", base])? != "commit" {
                    bail!("Retained session baseline does not agree with this repository");
                }
            }
        }
        (id, binding)
    } else {
        let binding = Repository::capture(root, common)?;
        let id = crate::ids::Uuid::new_v4().to_string();
        tx.execute(
            "INSERT INTO projects(id,name,path,common_dir) VALUES(?1,?2,?3,?4)",
            params![
                id,
                root.file_name().unwrap_or_default().to_string_lossy(),
                root.to_string_lossy(),
                common.to_string_lossy()
            ],
        )?;
        (id, binding)
    };
    binding.validate()?;
    tx.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2)",
        params![
            format!("repository_identity:{id}"),
            serde_json::to_string(&binding)?
        ],
    )?;
    tx.commit()?;
    Ok(id)
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Worktree {
    version: u32,
    root: Directory,
    git_dir: Directory,
    branch: String,
}
impl Worktree {
    pub fn git_dir(&self) -> &Path {
        &self.git_dir.path
    }
    pub fn validate_metadata(&self) -> Result<()> {
        if self.version != 1 || !self.root.path.is_absolute() || !self.git_dir.path.is_absolute() {
            bail!("Unsupported historical workspace identity; binding retained");
        }
        Ok(())
    }
    /// A final filesystem-only check cannot recapture a replacement as history.
    pub fn validate_directories(&self) -> Result<()> {
        self.validate_metadata()?;
        self.root.validate()?;
        self.git_dir.validate()
    }
    pub fn capture(repository: &Repository, path: &Path, branch: &str) -> Result<Self> {
        Self::capture_with_deadline(repository, path, branch, None)
    }
    pub fn capture_until(
        repository: &Repository,
        path: &Path,
        branch: &str,
        deadline: Instant,
    ) -> Result<Self> {
        Self::capture_with_deadline(repository, path, branch, Some(deadline))
    }
    fn capture_with_deadline(
        repository: &Repository,
        path: &Path,
        branch: &str,
        deadline: Option<Instant>,
    ) -> Result<Self> {
        match deadline {
            Some(deadline) => repository.validate_until(deadline)?,
            None => repository.validate()?,
        }
        let root = Directory::capture(path)?;
        let reader = GitReader::until(
            &root.path,
            deadline.unwrap_or_else(|| Instant::now() + Duration::from_secs(10)),
        )?;
        let git_dir = Directory::capture(Path::new(
            &reader.text(&["rev-parse", "--absolute-git-dir"])?,
        ))?;
        let value = Self {
            version: 1,
            root,
            git_dir,
            branch: branch.to_owned(),
        };
        value.validate_registration_until(repository, false, deadline)?;
        Ok(value)
    }
    pub fn validate(&self, repository: &Repository) -> Result<()> {
        self.validate_registration(repository, false)
    }
    /// Provider launch requires Git's current administrative lock as well as
    /// retained ownership metadata. General inspection/merge keeps its contract.
    pub fn validate_locked(&self, repository: &Repository) -> Result<()> {
        self.validate_registration(repository, true)
    }
    pub fn validate_locked_until(&self, repository: &Repository, deadline: Instant) -> Result<()> {
        self.validate_registration_until(repository, true, Some(deadline))
    }
    fn validate_registration(&self, repository: &Repository, require_locked: bool) -> Result<()> {
        self.validate_registration_until(repository, require_locked, None)
    }
    fn validate_registration_until(
        &self,
        repository: &Repository,
        require_locked: bool,
        deadline: Option<Instant>,
    ) -> Result<()> {
        match deadline {
            Some(deadline) => repository.validate_until(deadline)?,
            None => repository.validate()?,
        }
        if self.version != 1 {
            bail!("Unsupported worktree identity version; evidence retained");
        }
        self.root.validate()?;
        self.git_dir.validate()?;
        let reader = GitReader::until(
            &self.root.path,
            deadline.unwrap_or_else(|| Instant::now() + Duration::from_secs(10)),
        )?;
        crate::review::verify_identity(&reader, repository.common())?;
        if PathBuf::from(reader.text(&["rev-parse", "--absolute-git-dir"])?).canonicalize()?
            != self.git_dir.path
            || crate::integration::symbolic_head(&reader)?.as_deref()
                != Some(self.branch.as_bytes())
        {
            bail!("Worktree Git registration or branch changed; operation refused");
        }
        // Git's actual registry must still contain this exact checkout and branch.
        let records = reader.bytes(&["worktree", "list", "--porcelain", "-z"])?;
        let expected_path = format!("worktree {}", self.root.path.display());
        let expected_branch = format!("branch {}", self.branch);
        let mut found = false;
        for record in records
            .split(|b| *b == 0)
            .collect::<Vec<_>>()
            .split(|part| part.is_empty())
        {
            if record.contains(&expected_path.as_bytes())
                && record.contains(&expected_branch.as_bytes())
            {
                if require_locked
                    && !record
                        .iter()
                        .any(|field| *field == b"locked" || field.starts_with(b"locked "))
                {
                    bail!("Worktree is no longer locked in Git; provider launch refused, workspace retained");
                }
                found = true;
            }
        }
        if !found {
            bail!("Worktree is not registered to this repository and branch");
        }
        self.root.validate()?;
        self.git_dir.validate()?;
        Ok(())
    }
    pub fn agrees(&self, path: &Path, branch: &str) -> bool {
        self.root.path == path && self.branch == branch
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_lock_removed_by_its_holder_is_waited_for_and_never_shared() {
        // NL7: each holder takes the file away before letting go, as the last workspace does.
        use std::sync::atomic::{AtomicU32, Ordering};
        let temp = tempfile::tempdir().unwrap();
        let (holders, common) = (AtomicU32::new(0), temp.path());
        std::thread::scope(|scope| {
            for _ in 0..8 {
                scope.spawn(|| {
                    for _ in 0..40 {
                        let lock = operation_lock(common, 20_000, || Ok(())).unwrap();
                        assert_eq!(holders.fetch_add(1, Ordering::SeqCst), 0);
                        lock.validate_held().unwrap();
                        holders.fetch_sub(1, Ordering::SeqCst);
                        fs::remove_file(common.join("atlas-operation.lock")).unwrap();
                        drop(lock);
                    }
                });
            }
        });
        // A Git folder that is gone isn't made again.
        let gone = common.join("gone");
        assert!(operation_lock(&gone, 10, || Ok(())).is_err() && !gone.exists());
    }

    #[test]
    fn a_renumbered_volume_keeps_a_directory_and_a_replacement_doesnt() {
        // RID1: macOS numbers a volume when it mounts it.
        let temp = tempfile::tempdir().unwrap();
        let dir = temp.path().join("repo");
        fs::create_dir(&dir).unwrap();
        let recorded = Directory::capture(&dir).unwrap();
        let mut renumbered = recorded.clone();
        renumbered.device = renumbered.device.wrapping_add(2);
        renumbered.validate().unwrap();
        // Replaced at the path: another inode.
        fs::remove_dir(&dir).unwrap();
        fs::create_dir(temp.path().join("keep")).unwrap();
        fs::create_dir(&dir).unwrap();
        assert!(recorded.validate().is_err());
        assert!(renumbered.validate().is_err());
    }
}
