//! Explicit recovery of an already-owned retained workspace. No adoption or
//! deletion. The first SQLite commit freezes proof/base/intent together before
//! ISO is changed; retries use that original proof rather than recapturing it.
use crate::{
    database::Session,
    inspection::check_cancelled,
    repository_identity::{self, Repository, Worktree},
    review::GitReader,
    workspace_lifecycle,
};
use anyhow::{bail, Context, Result};
use iso_code::{
    restricted::{DirectoryIdentity, OwnerIntent, OwnerRecord, OWNER_KEY},
    state::ActiveWorktreeEntry,
    types::WorktreeState,
};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    fs::{File, OpenOptions},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};

const LIMIT: i64 = 64 * 1024;
/// `text` reads any workspace record, including a cleanup journal or an
/// incomplete annotation that copies the session record; their writers keep
/// their own bounds.
const READ_LIMIT: i64 = crate::database::EMBEDDED_RECORD_LIMIT as i64;

/// Runtime-lifetime file descriptors pin the current SQLite/WAL/SHM inodes.
/// This is an admission token, not persisted migration identity. Never recapture
/// replacements while the original runtime/connection still owns private data.
#[derive(Clone)]
pub struct DatabaseFiles {
    data: DirectoryIdentity,
    files: Arc<Vec<(PathBuf, File)>>,
}

impl DatabaseFiles {
    pub fn capture(conn: &Connection, data: &Path) -> Result<Self> {
        Self::preserve_sidecars(conn)?;
        let directory = DirectoryIdentity::capture(data)?;
        Self::connection_file(conn)?;
        let mut files = Vec::new();
        for suffix in ["", "-wal", "-shm"] {
            let path = data.join(format!("atlas.sqlite3{suffix}"));
            let file = OpenOptions::new()
                .read(true)
                .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
                .open(&path)
                .context("Original reconciliation database files unavailable; retained")?;
            if !file.metadata()?.is_file() {
                bail!("Reconciliation database file is not regular; retained");
            }
            files.push((path, file));
        }
        let proof = Self {
            data: directory,
            files: Arc::new(files),
        };
        proof.validate_connection(conn)?;
        Ok(proof)
    }

    fn connection_file(conn: &Connection) -> Result<()> {
        let mut moved: libc::c_int = 1;
        // Bundled Unix SQLite exposes the actual opened main-file identity.
        // The connection and output pointer remain alive throughout this call.
        let result = unsafe {
            rusqlite::ffi::sqlite3_file_control(
                conn.handle(),
                c"main".as_ptr(),
                rusqlite::ffi::SQLITE_FCNTL_HAS_MOVED,
                (&mut moved as *mut libc::c_int).cast(),
            )
        };
        if result != rusqlite::ffi::SQLITE_OK || moved != 0 {
            bail!("Opened reconciliation database moved or cannot be verified; retained");
        }
        Ok(())
    }

    pub(crate) fn preserve_sidecars(conn: &Connection) -> Result<()> {
        // SQLite's default last-close cleanup unlinks the *named* WAL/SHM.
        // Retain them so replacement sentinels cannot be deleted on shutdown.
        let mut persist: libc::c_int = 1;
        let result = unsafe {
            rusqlite::ffi::sqlite3_file_control(
                conn.handle(),
                c"main".as_ptr(),
                rusqlite::ffi::SQLITE_FCNTL_PERSIST_WAL,
                (&mut persist as *mut libc::c_int).cast(),
            )
        };
        if result != rusqlite::ffi::SQLITE_OK {
            bail!("Reconciliation database sidecar retention cannot be verified");
        }
        conn.set_db_config(
            rusqlite::config::DbConfig::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE,
            true,
        )?;
        Ok(())
    }

    pub(crate) fn validate_files(&self) -> Result<()> {
        check_cancelled()?;
        self.data.validate()?;
        for (path, file) in self.files.iter() {
            let original = file.metadata()?;
            let named = std::fs::symlink_metadata(path)
                .context("Original reconciliation database file disappeared; retained")?;
            if !named.is_file() || named.dev() != original.dev() || named.ino() != original.ino() {
                bail!("Named reconciliation database or WAL/SHM identity changed; retained");
            }
        }
        self.data.validate()?;
        Ok(())
    }

    pub fn validate_connection(&self, conn: &Connection) -> Result<()> {
        self.validate_files()?;
        Self::connection_file(conn)?;
        self.validate_files()
    }

    /// Metadata-only comparison with the runtime-original private data folder.
    /// Completed replay must not recapture absent workspace/ISO paths or adopt
    /// a replacement folder identity from the stored journal.
    pub(crate) fn validate_cleanup_data_identity(
        &self,
        original: &DirectoryIdentity,
    ) -> Result<()> {
        // RID1: path and inode; the volume's device number can change after a
        // restart.
        if original.path != self.data.path || original.inode != self.data.inode {
            bail!(
                "Cleanup owner data identity differs from runtime-original private data; retained"
            );
        }
        Ok(())
    }

    /// Narrow admission for cleanup intent workers. Keep existing recovery
    /// contracts unchanged; these workers require the supplied original data
    /// path and single-linked original main/WAL/SHM, including the held files.
    pub(crate) fn validate_cleanup_files(&self, data: &Path) -> Result<()> {
        if self.data.path != data {
            bail!("Cleanup data path differs from runtime-original private data");
        }
        self.validate_files()?;
        for (path, file) in self.files.iter() {
            if file.metadata()?.nlink() != 1 || std::fs::symlink_metadata(path)?.nlink() != 1 {
                bail!("Cleanup database family is hardlinked; retained");
            }
        }
        self.validate_files()
    }
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Journal {
    version: u32,
    session_id: String,
    project_id: String,
    repository: Repository,
    owner: OwnerRecord,
    worktree: Worktree,
    entry: ActiveWorktreeEntry,
    state: String,
}

pub(crate) fn equal(a: &impl Serialize, b: &impl Serialize) -> Result<bool> {
    Ok(serde_json::to_value(a)? == serde_json::to_value(b)?)
}

pub(crate) fn lock_error(error: anyhow::Error) -> iso_code::error::WorktreeError {
    iso_code::error::WorktreeError::Io(std::io::Error::new(
        std::io::ErrorKind::InvalidData,
        format!("{error:#}"),
    ))
}

pub(crate) fn text(conn: &Connection, key: &str) -> Result<Option<String>> {
    let record: Option<(i64, Option<String>)> = conn
        .query_row(
            "SELECT length(CAST(value AS BLOB)),CASE WHEN length(CAST(value AS BLOB))<=?2 THEN value END FROM metadata WHERE key=?1",
            params![key, READ_LIMIT],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let Some((length, value)) = record else {
        return Ok(None);
    };
    if !(0..=READ_LIMIT).contains(&length) {
        bail!("Reconciliation record exceeds its limit; existing bytes retained");
    }
    Ok(Some(value.context(
        "Reconciliation record is unavailable; retained",
    )?))
}

pub(crate) fn session(conn: &Connection, expected: &Session) -> Result<(Session, Value)> {
    let (project, length, data): (String, i64, Option<String>) = conn.query_row(
        "SELECT project_id,length(CAST(data AS BLOB)),CASE WHEN length(CAST(data AS BLOB))<=?2 THEN data END FROM sessions WHERE id=?1",
        params![&expected.id, crate::database::SESSION_RECORD_LIMIT as i64],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    if !(0..=crate::database::SESSION_RECORD_LIMIT as i64).contains(&length) {
        bail!("Retained session exceeds its limit");
    }
    let data = data.context("Retained session is unavailable")?;
    let current: Session = serde_json::from_str(&data)?;
    if project != expected.project_id
        || current.id != expected.id
        || current.project_id != expected.project_id
        || current.workspace != expected.workspace
        || current.branch != expected.branch
        || current.created_at != expected.created_at
        || !matches!(
            current.state.as_str(),
            "stopped" | "exited" | "failed" | "interrupted"
        )
    {
        bail!("Session identity or retained lifecycle changed; reconciliation refused");
    }
    Ok((current, serde_json::from_str(&data)?))
}

fn entry(
    session: &Session,
    repository: &Repository,
    data: &Path,
) -> Result<(OwnerRecord, ActiveWorktreeEntry)> {
    let intent = OwnerIntent::capture(
        &session.id,
        &session.project_id,
        data,
        repository.root(),
        repository.common(),
    )?;
    if intent.path != Path::new(&session.workspace) || intent.branch != session.branch {
        bail!("Session is outside its exact private workspace; retained");
    }
    let entry = iso_code::restricted::retained_entry(&intent)?
        .context("Retained ISO entry is missing; no state was initialized")?;
    let owner: OwnerRecord = serde_json::from_value(
        entry
            .extra
            .get(OWNER_KEY)
            .context("Recorded Noon owner is required; legacy adoption is a separate action")?
            .clone(),
    )?;
    owner.validate_metadata()?;
    owner.intent.validate()?;
    let mut comparable = intent;
    comparable.extra = owner.intent.extra.clone();
    // RID1: the same directories by path and inode, whatever the device number.
    if !owner.intent.same_owner(&comparable)
        || entry.path != session.workspace
        || entry.branch != session.branch
        || entry.base_commit != owner.base_commit
        || session
            .base_commit
            .as_ref()
            .is_some_and(|base| *base != owner.base_commit)
        || !matches!(entry.state, WorktreeState::Creating | WorktreeState::Locked)
    {
        bail!("Session, historical owner, creation base or ISO lifecycle disagree; retained");
    }
    Ok((owner, entry))
}

fn filesystem(journal: &Journal) -> Result<()> {
    check_cancelled()?;
    journal.repository.validate_directories()?;
    journal.owner.intent.validate()?;
    DirectoryIdentity::capture(&journal.owner.intent.path)?;
    journal.worktree.validate_directories()
}

fn evidence(journal: &Journal, observed: &ActiveWorktreeEntry, deadline: Instant) -> Result<()> {
    filesystem(journal)?;
    journal
        .worktree
        .validate_locked_until(&journal.repository, deadline)?;
    if !journal.worktree.agrees(
        &journal.owner.intent.path,
        &format!("refs/heads/{}", journal.owner.intent.branch),
    ) {
        bail!("Frozen workspace proof contradicts retained owner");
    }
    let git = GitReader::until(&journal.owner.intent.path, deadline)?;
    // Validate the actual unresolved Git admin path with no-follow component
    // traversal as well as the stored historical canonical directory proof.
    DirectoryIdentity::capture(Path::new(&git.text(&["rev-parse", "--absolute-git-dir"])?))?;
    if git.text(&["cat-file", "-t", &journal.owner.base_commit])? != "commit" {
        bail!("Retained creation baseline is not a commit; moving HEAD is never a baseline");
    }
    if observed.state == WorktreeState::Creating
        && git.text(&["rev-parse", "--verify", "HEAD^{commit}"])? != journal.owner.base_commit
    {
        bail!("Materialized Creating checkout no longer matches its original baseline");
    }
    if !equal(
        &iso_code::restricted::retained_entry(&journal.owner.intent)?
            .context("Retained entry disappeared")?,
        observed,
    )? {
        bail!("ISO creation evidence changed during validation; retained");
    }
    filesystem(journal)
}

fn database_proof(
    conn: &Connection,
    expected: &Session,
    journal: &Journal,
    files: &DatabaseFiles,
) -> Result<()> {
    files.validate_connection(conn)?;
    let (current, _) = session(conn, expected)?;
    if current.base_commit.as_ref() != Some(&journal.owner.base_commit)
        || !equal(
            &repository_identity::load_record(conn, &expected.project_id)?,
            &journal.repository,
        )?
        || !equal(
            &workspace_lifecycle::binding(conn, &expected.id)?
                .context("Frozen workspace proof disappeared")?,
            &journal.worktree,
        )?
    {
        bail!("Durable reconciliation baseline or historical proof changed; retained");
    }
    filesystem(journal)?;
    files.validate_connection(conn)
}

fn authorized_proof(
    conn: &Connection,
    expected: &Session,
    journal: &Journal,
    files: &DatabaseFiles,
) -> Result<()> {
    database_proof(conn, expected, journal, files)?;
    let stored: Journal = serde_json::from_str(
        &text(conn, &format!("workspace_reconciliation:{}", expected.id))?
            .context("Reconciliation intent disappeared; retained")?,
    )
    .context("Invalid reconciliation intent; retained")?;
    if !equal(&stored, journal)? {
        bail!("Reconciliation intent changed; retained");
    }
    filesystem(journal)?;
    files.validate_connection(conn)
}

pub fn reconcile(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
) -> Result<Value> {
    let deadline = Instant::now() + Duration::from_secs(30);
    check_cancelled()?;
    files.validate_files()?;
    // Database::open performs startup lifecycle recovery; workers must never
    // invoke it. This connection only reads or performs narrow transactions.
    let mut conn = Connection::open_with_flags(
        data.join("atlas.sqlite3"),
        rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )?;
    files.validate_connection(&conn)?;
    DatabaseFiles::preserve_sidecars(&conn)?;
    conn.busy_timeout(Duration::from_secs(5))?;
    conn.pragma_update(None, "synchronous", "FULL")?;
    let (current, _) = session(&conn, &expected)?;
    let key = format!("workspace_reconciliation:{}", expected.id);
    let previous = text(&conn, &key)?;
    let historical = workspace_lifecycle::binding(&conn, &expected.id)?;
    repository.validate_until(deadline)?;
    let (owner, observed) = entry(&current, &repository, data)?;
    let mut journal = if let Some(previous) = &previous {
        let journal: Journal = serde_json::from_str(previous)
            .context("Invalid reconciliation intent; bytes retained")?;
        if journal.version != 1
            || !matches!(journal.state.as_str(), "prepared" | "completed")
            || !matches!(
                journal.entry.state,
                WorktreeState::Creating | WorktreeState::Locked
            )
            || journal.session_id != expected.id
            || journal.project_id != expected.project_id
            || !equal(&journal.repository, &repository)?
            || journal.owner != owner
        {
            bail!("Unsupported or conflicting reconciliation intent; retained");
        }
        authorized_proof(&conn, &expected, &journal, &files)?;
        journal
    } else {
        DirectoryIdentity::capture(Path::new(&current.workspace))
            .context("Workspace materialization is incomplete or unsafe; partial files retained")?;
        // Historical proof is never replaced. A missing proof is captured once
        // only on this explicit action with an existing historical ISO owner.
        let worktree = match historical {
            Some(proof) => proof,
            None => Worktree::capture_until(
                &repository,
                Path::new(&current.workspace),
                &format!("refs/heads/{}", current.branch),
                deadline,
            )?,
        };
        Journal {
            version: 1,
            session_id: expected.id.clone(),
            project_id: expected.project_id.clone(),
            repository,
            owner,
            worktree,
            entry: observed.clone(),
            state: "prepared".into(),
        }
    };
    let mut promoted = journal.entry.clone();
    promoted.state = WorktreeState::Locked;
    if !equal(&observed, &journal.entry)? && !equal(&observed, &promoted)? {
        bail!("Retained ISO entry contradicts the original reconciliation intent; preserved");
    }
    evidence(&journal, &observed, deadline)?;
    check_cancelled()?;
    // Completed explicit recovery is also a true no-op: do not rewrite even
    // the common operation-lock payload on repeat or after restart.
    if journal.state == "completed" {
        if !equal(&observed, &promoted)? {
            bail!("Completed reconciliation lifecycle changed; retained");
        }
        authorized_proof(&conn, &expected, &journal, &files)?;
        return Ok(
            json!({"version":1,"session_id":expected.id,"kind":"retained","mutation_performed":false,"base_commit":journal.owner.base_commit}),
        );
    }
    // Already valid retained work is a true nonmutating no-op.
    if previous.is_none()
        && current.base_commit.is_some()
        && observed.state == WorktreeState::Locked
        && workspace_lifecycle::binding(&conn, &expected.id)?.is_some()
    {
        database_proof(&conn, &expected, &journal, &files)?;
        return Ok(
            json!({"version":1,"session_id":expected.id,"kind":"retained","mutation_performed":false,"base_commit":journal.owner.base_commit}),
        );
    }
    let _lock = iso_code::lock::StateLock::acquire_existing_checked(
        &journal.repository.common().join("atlas-operation.lock"),
        5000,
        || {
            (|| {
                if Instant::now() >= deadline {
                    bail!("Reconciliation deadline exhausted; retained");
                }
                files.validate_connection(&conn)?;
                filesystem(&journal).and_then(|()| {
                    if previous.is_some() {
                        authorized_proof(&conn, &expected, &journal, &files)?;
                    }
                    Ok(())
                })
            })()
            .map_err(lock_error)
        },
    )?;
    evidence(&journal, &observed, deadline)?;
    files.validate_connection(&conn)?;
    if previous.is_none() {
        let bytes = serde_json::to_string(&journal)?;
        if bytes.len() > LIMIT as usize {
            bail!("Reconciliation intent exceeds its limit; retained");
        }
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        files.validate_connection(&tx)?;
        let (now, mut raw) = session(&tx, &expected)?;
        if now
            .base_commit
            .as_ref()
            .is_some_and(|base| *base != journal.owner.base_commit)
            || !equal(
                &repository_identity::load_record(&tx, &expected.project_id)?,
                &journal.repository,
            )?
        {
            bail!("Retained baseline or project binding changed before persistence");
        }
        match workspace_lifecycle::binding(&tx, &expected.id)? {
            Some(proof) if !equal(&proof, &journal.worktree)? => {
                bail!("Historical workspace proof changed; retained")
            }
            Some(_) => {}
            None => {
                tx.execute(
                    "INSERT INTO metadata(key,value) VALUES(?1,?2)",
                    params![
                        format!("worktree_identity:{}", expected.id),
                        serde_json::to_string(&journal.worktree)?
                    ],
                )?;
            }
        }
        if now.base_commit.is_none() {
            raw.as_object_mut()
                .context("Invalid session object")?
                .insert("base_commit".into(), json!(journal.owner.base_commit));
            tx.execute(
                "UPDATE sessions SET data=?1 WHERE id=?2",
                params![serde_json::to_string(&raw)?, expected.id],
            )?;
        }
        tx.execute(
            "INSERT INTO metadata(key,value) VALUES(?1,?2)",
            params![key, bytes],
        )?;
        filesystem(&journal)?;
        files.validate_connection(&tx)?;
        tx.commit()?;
    } else {
        authorized_proof(&conn, &expected, &journal, &files)?;
    }
    if observed.state == WorktreeState::Creating {
        iso_code::restricted::retain_materialized(&journal.owner, &journal.entry, || {
            (|| {
                authorized_proof(&conn, &expected, &journal, &files)?;
                // The state-lock wait can outlive the earlier Git diagnostics.
                // Recheck actual Locked registration and Creating HEAD before
                // lock payloads, before state staging and immediately before
                // atomic rename. Keep the original proof through every check.
                evidence(&journal, &journal.entry, deadline)?;
                authorized_proof(&conn, &expected, &journal, &files)
            })().map_err(lock_error)
        }).context("Reconciliation proof/intent retained; ISO transition incomplete, retry this explicit action after inspection")?;
    }
    evidence(&journal, &promoted, deadline)?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    authorized_proof(&tx, &expected, &journal, &files)?;
    journal.state = "completed".into();
    tx.execute(
        "UPDATE metadata SET value=?1 WHERE key=?2",
        params![serde_json::to_string(&journal)?, key],
    )?;
    filesystem(&journal)?;
    files.validate_connection(&tx)?;
    tx.commit()?;
    Ok(
        json!({"version":1,"session_id":expected.id,"kind":"retained","mutation_performed":true,"base_commit":journal.owner.base_commit}),
    )
}
