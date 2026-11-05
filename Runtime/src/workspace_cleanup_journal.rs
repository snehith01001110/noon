//! Original cleanup intent and explicit fixed-manifest file removal.
//! record_requested remains a no-effect recorder. commit requires fresh admission,
//! closed external writers and a durable Deleting phase; no automatic restart
//! retry or raw session/history update occurs.
//!
//! A version 2 request (CL1) is full-trace cleanup: ignored files go with the
//! workspace, and after a durable Forgetting phase the task's worktree
//! registration, its ISO entry and (when merged and not checked out) its
//! branch are removed. Forgetting is safe to repeat explicitly.
use crate::{
    database::Session,
    inspection::check_cancelled,
    integration,
    repository_identity::{self, Repository, Worktree},
    review::GitReader,
    workspace_lifecycle,
    workspace_reconciliation::{equal, lock_error, text, DatabaseFiles},
};
use anyhow::{bail, Context, Result};
use iso_code::{
    lock::StateLock,
    restricted::{
        with_owned_locked_checked, with_owned_locked_files_checked, DirectoryIdentity, OwnerIntent,
        OwnerRecord, OWNER_KEY,
    },
    state::ActiveWorktreeEntry,
    types::WorktreeState,
};
use rusqlite::{
    hooks::{AuthAction, AuthContext, Authorization},
    params, Connection, OpenFlags, Transaction, TransactionBehavior,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs,
    io::Read,
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

/// A journal copies the session record (`raw_session`).
const RECORD_LIMIT: usize = crate::database::EMBEDDED_RECORD_LIMIT;

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub version: u32,
    pub request_id: String,
    pub confirmed: bool,
    pub session_id: String,
    pub workspace: String,
    pub branch: String,
    pub base_commit: String,
    pub expected_head: String,
    pub target_ref: String,
    pub expected_target: String,
}
impl Request {
    fn validate(&self, expected: &Session) -> Result<()> {
        uuid::Uuid::parse_str(&self.request_id)?;
        uuid::Uuid::parse_str(&self.session_id)?;
        for oid in [
            &self.base_commit,
            &self.expected_head,
            &self.expected_target,
        ] {
            crate::review::validate_oid(oid)?;
        }
        if !matches!(self.version, 1 | 2)
            || !self.confirmed
            || self.session_id != expected.id
            || self.workspace != expected.workspace
            || self.branch != expected.branch
            || expected.base_commit.as_ref() != Some(&self.base_commit)
            || !self.target_ref.starts_with("refs/heads/")
            || self.target_ref.len() > 1024
            || self
                .target_ref
                .split('/')
                .any(|s| s.is_empty() || s == "." || s == "..")
            || self.target_ref.contains(['\n', '\r', '\0'])
            // A branch is never "merged" into itself.
            || self.target_ref == format!("refs/heads/{}", self.branch)
        {
            bail!("Explicit original cleanup request is invalid; retained");
        }
        Ok(())
    }
}

/// Historical result only; this is never authority to repeat an effect.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "kind", deny_unknown_fields)]
pub enum CompletedOutcome {
    Removed,
    Retained {
        reason: String,
    },
    /// Files, worktree registration and ISO entry removed. The branch too,
    /// unless `branch_retained` says why it was kept.
    RemovedAll {
        removed_file_bytes: u64,
        branch_retained: Option<String>,
    },
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "phase", deny_unknown_fields)]
enum Phase {
    Requested,
    Deleting {
        manifest_digest: String,
    },
    /// Files are gone; Git and ISO bookkeeping is being removed.
    Forgetting {
        removed_file_bytes: u64,
    },
    Completed {
        outcome: CompletedOutcome,
    },
    Uncertain {
        reason: String,
    },
    /// CL8: an interrupted deletion is being undone: tracked files of the
    /// cleaned HEAD that are missing are written back, then this record is
    /// dropped. Finishing again completes it.
    Readmitting {
        reason: String,
    },
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Recorded {
    Requested,
    AlreadyCompleted(CompletedOutcome),
    /// Files removed; an explicit retry finishes the bookkeeping.
    Forgetting,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
struct FileProof {
    path: PathBuf,
    device: u64,
    inode: u64,
    digest: String,
    limit: u64,
}
impl FileProof {
    fn capture(path: &Path, limit: u64) -> Result<Self> {
        DirectoryIdentity::capture(path.parent().context("File parent is missing")?)?;
        let file = fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
            .open(path)?;
        let meta = file.metadata()?;
        if !meta.is_file() || meta.nlink() != 1 || meta.len() > limit {
            bail!("Original administrative file is unsafe or oversized; retained");
        }
        let mut bytes = Vec::new();
        file.take(limit + 1).read_to_end(&mut bytes)?;
        let named = fs::symlink_metadata(path)?;
        if bytes.len() as u64 > limit
            || !named.is_file()
            || named.nlink() != 1
            || named.dev() != meta.dev()
            || named.ino() != meta.ino()
        {
            bail!("Original administrative file changed; retained");
        }
        Ok(Self {
            path: path.into(),
            device: meta.dev(),
            inode: meta.ino(),
            digest: format!("{:x}", Sha256::digest(bytes)),
            limit,
        })
    }
    /// The same file with the same bytes: path, inode, digest and limit. The
    /// device number can change after a restart (RID1).
    fn validate(&self) -> Result<()> {
        let current = Self::capture(&self.path, self.limit)?;
        if current.path != self.path
            || current.inode != self.inode
            || current.digest != self.digest
            || current.limit != self.limit
        {
            bail!("Original administrative bytes or identity changed; retained");
        }
        Ok(())
    }
}

// Pin the closest existing parent of absent loose refs, so packed refs are
// supported without accepting a newly created or symlinked intermediate path.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "kind", deny_unknown_fields)]
enum NamedProof {
    File {
        parent: DirectoryIdentity,
        file: FileProof,
    },
    Directory {
        directory: DirectoryIdentity,
    },
    Absent {
        parent: DirectoryIdentity,
        missing: PathBuf,
    },
}

#[derive(PartialEq, Eq)]
/// What a recorded path is: a directory's inode, or a file's inode and digest.
/// Not its device number (RID1): the owner can have been recorded before a
/// restart renumbered the volume, the cleanup's proofs after.
enum OriginalFingerprint {
    Directory(u64),
    File(u64, String),
}

fn bind_original_path(
    paths: &mut BTreeMap<PathBuf, OriginalFingerprint>,
    path: &Path,
    fingerprint: OriginalFingerprint,
) -> Result<()> {
    if let Some(original) = paths.get(path) {
        if original != &fingerprint {
            bail!("Contradictory original cleanup path fingerprints; retained");
        }
    } else {
        paths.insert(path.into(), fingerprint);
    }
    Ok(())
}

fn bind_original_directory(
    paths: &mut BTreeMap<PathBuf, OriginalFingerprint>,
    directory: &DirectoryIdentity,
) -> Result<()> {
    bind_original_path(
        paths,
        &directory.path,
        OriginalFingerprint::Directory(directory.inode),
    )
}
impl NamedProof {
    fn capture(path: &Path, limit: u64) -> Result<Self> {
        match fs::symlink_metadata(path) {
            Ok(m) if m.is_dir() => Ok(Self::Directory {
                directory: DirectoryIdentity::capture(path)?,
            }),
            Ok(_) => Ok(Self::File {
                parent: DirectoryIdentity::capture(path.parent().context("Missing parent")?)?,
                file: FileProof::capture(path, limit)?,
            }),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                let mut missing = path.to_path_buf();
                loop {
                    let parent = missing
                        .parent()
                        .context("Absent path has no existing parent")?;
                    match fs::symlink_metadata(parent) {
                        Ok(_) => {
                            return Ok(Self::Absent {
                                parent: DirectoryIdentity::capture(parent)?,
                                missing,
                            })
                        }
                        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                            missing = parent.into()
                        }
                        Err(e) => return Err(e.into()),
                    }
                }
            }
            Err(e) => Err(e.into()),
        }
    }
    fn validate(&self) -> Result<()> {
        match self {
            Self::File { parent, file } => {
                parent.validate()?;
                file.validate()?;
                parent.validate()?;
            }
            Self::Directory { directory } => directory.validate()?,
            Self::Absent { parent, missing } => {
                parent.validate()?;
                match fs::symlink_metadata(missing) {
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                    _ => bail!("Previously absent administrative path changed; retained"),
                }
                parent.validate()?;
            }
        }
        Ok(())
    }
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Journal {
    version: u32,
    request: Request,
    raw_session: String,
    repository: Repository,
    worktree: Worktree,
    owner: OwnerRecord,
    entry: ActiveWorktreeEntry,
    directories: Vec<DirectoryIdentity>,
    administrative: Vec<NamedProof>,
    iso_home: DirectoryIdentity,
    iso_state: FileProof,
    phase: Phase,
}

fn absolute_metadata_path(path: &Path) -> bool {
    path.is_absolute()
        && !path.components().any(|c| {
            matches!(
                c,
                std::path::Component::ParentDir | std::path::Component::CurDir
            )
        })
}
fn file_metadata(file: &FileProof, path: &Path, limit: u64) -> Result<()> {
    if file.path != path
        || !absolute_metadata_path(path)
        || file.limit != limit
        || file.digest.len() != 64
        || !file
            .digest
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        bail!("Malformed original file fingerprint; cleanup history retained");
    }
    Ok(())
}
impl Journal {
    fn validate_shape(&self) -> Result<()> {
        if self.directories.len() != 3
            || self.administrative.len() != 12
            || self.iso_home.path != self.owner.intent.common.path.join("atlas-iso")
            || !absolute_metadata_path(&self.iso_home.path)
        {
            bail!("Incomplete original cleanup proof shape; retained");
        }
        file_metadata(
            &self.iso_state,
            &self.iso_home.path.join("state.json"),
            1024 * 1024,
        )?;
        let worktree = serde_json::to_value(&self.worktree)?;
        for (index, key, path) in [
            (0, "root", self.owner.intent.path.as_path()),
            (1, "git_dir", self.worktree.git_dir()),
        ] {
            let directory = &self.directories[index];
            // RID1: path and inode; the worktree binding can be from before a
            // restart renumbered the volume, the cleanup's proof from after.
            if directory.path != path
                || !absolute_metadata_path(path)
                || worktree[key]["inode"].as_u64() != Some(directory.inode)
            {
                bail!("Original directory proof contradicts historical workspace; retained");
            }
        }
        let root_admin = &self.directories[2].path;
        if !absolute_metadata_path(root_admin) {
            bail!("Malformed original root administration path; retained");
        }
        let paths = [
            (self.owner.intent.path.join(".git"), 4096, false),
            (self.repository.root().join(".git"), 4096, false),
            (root_admin.join("HEAD"), 4096, false),
            (root_admin.join("gitdir"), 4096, true),
            (root_admin.join("commondir"), 4096, true),
            (self.worktree.git_dir().join("HEAD"), 4096, false),
            (self.worktree.git_dir().join("gitdir"), 4096, false),
            (self.worktree.git_dir().join("commondir"), 4096, false),
            (self.worktree.git_dir().join("locked"), 128, false),
            (
                self.repository.common().join("packed-refs"),
                2 * 1024 * 1024,
                true,
            ),
            (
                self.repository.common().join(&self.request.target_ref),
                4096,
                true,
            ),
            (
                self.repository
                    .common()
                    .join(format!("refs/heads/{}", self.request.branch)),
                4096,
                true,
            ),
        ];
        for (index, (named, (path, limit, absent))) in
            self.administrative.iter().zip(paths).enumerate()
        {
            match named {
                NamedProof::File { parent, file } => {
                    if Some(parent.path.as_path()) != path.parent()
                        || !absolute_metadata_path(&parent.path)
                    {
                        bail!("Malformed original file parent; retained");
                    }
                    file_metadata(file, &path, limit)?;
                    if index == 8
                        && file.digest
                            != format!(
                                "{:x}",
                                Sha256::digest(
                                    b"Atlas workspace: retain until explicitly reviewed\n"
                                )
                            )
                    {
                        bail!(
                            "Original retention fingerprint contradicts Noon ownership; retained"
                        );
                    }
                }
                NamedProof::Directory { directory }
                    if index == 1 && directory.path == path && absolute_metadata_path(&path) => {}
                NamedProof::Absent { parent, missing }
                    if absent
                        && absolute_metadata_path(&parent.path)
                        && absolute_metadata_path(missing)
                        && missing.parent() == Some(parent.path.as_path())
                        && path.starts_with(missing) => {}
                _ => bail!("Malformed original administrative proof; retained"),
            }
        }
        self.validate_original_paths()?;
        Ok(())
    }

    // Historical consistency only: Completed replay must work after the
    // original paths have disappeared, without recapturing today's namespace.
    fn validate_original_paths(&self) -> Result<()> {
        let mut paths = BTreeMap::new();
        for directory in [
            &self.owner.intent.data,
            &self.owner.intent.root,
            &self.owner.intent.common,
            &self.iso_home,
        ]
        .into_iter()
        .chain(self.directories.iter())
        {
            bind_original_directory(&mut paths, directory)?;
        }
        bind_original_path(
            &mut paths,
            &self.iso_state.path,
            OriginalFingerprint::File(self.iso_state.inode, self.iso_state.digest.clone()),
        )?;
        let mut absent = Vec::new();
        for proof in &self.administrative {
            match proof {
                NamedProof::File { parent, file } => {
                    bind_original_directory(&mut paths, parent)?;
                    bind_original_path(
                        &mut paths,
                        &file.path,
                        OriginalFingerprint::File(file.inode, file.digest.clone()),
                    )?;
                }
                NamedProof::Directory { directory } => {
                    bind_original_directory(&mut paths, directory)?;
                }
                NamedProof::Absent { parent, missing } => {
                    bind_original_directory(&mut paths, parent)?;
                    absent.push(missing);
                }
            }
        }
        if absent
            .iter()
            .any(|missing| paths.keys().any(|path| path.starts_with(missing)))
        {
            bail!("Original cleanup absence contradicts a present path; retained");
        }
        Ok(())
    }
}

fn live(deadline: Instant) -> Result<()> {
    check_cancelled()?;
    if Instant::now() >= deadline {
        bail!("Cleanup journal deadline elapsed; retained");
    }
    Ok(())
}
fn authorize(context: AuthContext<'_>, writable: bool) -> Authorization {
    // A parameterized INSERT can still execute a schema-installed trigger.
    // Deny all trigger/view origin and every nonmetadata mutation, including DDL.
    if context.accessor.is_some() || context.database_name.is_some_and(|n| n != "main") {
        return Authorization::Deny;
    }
    match context.action {
        AuthAction::Select | AuthAction::Transaction { .. } | AuthAction::Recursive => {
            Authorization::Allow
        }
        AuthAction::Read {
            table_name: "sessions" | "projects" | "metadata" | "integrations",
            ..
        } => Authorization::Allow,
        AuthAction::Function {
            function_name: "length" | "count",
        } => Authorization::Allow,
        AuthAction::Insert {
            table_name: "metadata",
        } if writable => Authorization::Allow,
        _ => Authorization::Deny,
    }
}
fn open(
    data: &Path,
    files: &DatabaseFiles,
    deadline: Instant,
    writable: bool,
) -> Result<Connection> {
    open_mode(data, files, deadline, writable, false, false)
}
/// `updating` allows changing a metadata value; `deleting` (CL8 only)
/// also allows deleting a metadata row.
fn open_mode(
    data: &Path,
    files: &DatabaseFiles,
    deadline: Instant,
    writable: bool,
    updating: bool,
    deleting: bool,
) -> Result<Connection> {
    live(deadline)?;
    files.validate_cleanup_files(data)?;
    let conn = Connection::open_with_flags(
        data.join("atlas.sqlite3"),
        (if writable {
            OpenFlags::SQLITE_OPEN_READ_WRITE
        } else {
            OpenFlags::SQLITE_OPEN_READ_ONLY
        }) | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )?;
    // No Database::open: startup recovery is forbidden on this worker.
    DatabaseFiles::preserve_sidecars(&conn)?;
    conn.progress_handler(
        1000,
        Some(move || Instant::now() >= deadline || check_cancelled().is_err()),
    )?;
    conn.busy_timeout(
        deadline
            .saturating_duration_since(Instant::now())
            .min(Duration::from_secs(2)),
    )?;
    files.validate_connection(&conn)?;
    if writable {
        conn.pragma_update(None, "synchronous", "FULL")?;
    }
    conn.authorizer(Some(move |c: AuthContext<'_>| {
        if c.accessor.is_none()
            && c.database_name == Some("main")
            && (updating
                && matches!(
                    c.action,
                    AuthAction::Update {
                        table_name: "metadata",
                        column_name: "value"
                    }
                )
                || deleting
                    && matches!(
                        c.action,
                        AuthAction::Delete {
                            table_name: "metadata"
                        }
                    ))
        {
            Authorization::Allow
        } else {
            authorize(c, writable)
        }
    }))?;
    live(deadline)?;
    Ok(conn)
}

fn raw_session(conn: &Connection, expected: &Session) -> Result<String> {
    let (project, size, raw): (String, i64, Option<String>) = conn.query_row(
        "SELECT project_id,length(CAST(data AS BLOB)),CASE WHEN length(CAST(data AS BLOB))<=?2 THEN data END FROM sessions WHERE id=?1",
        rusqlite::params![&expected.id, crate::database::SESSION_RECORD_LIMIT as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
    if !(0..=crate::database::SESSION_RECORD_LIMIT as i64).contains(&size) {
        bail!("Original session exceeds its bound; retained");
    }
    let raw = raw.context("Original session is missing")?;
    let current: Session = serde_json::from_str(&raw)?;
    if project != expected.project_id
        || current.id != expected.id
        || current.project_id != expected.project_id
        || current.workspace != expected.workspace
        || current.branch != expected.branch
        || current.base_commit != expected.base_commit
        || current.created_at != expected.created_at
        || !equal(&current, expected)?
        || !matches!(
            current.state.as_str(),
            "stopped" | "exited" | "failed" | "interrupted"
        )
    {
        bail!("Original session identity, baseline or stopped lifecycle changed; retained");
    }
    Ok(raw)
}
fn bindings(
    conn: &Connection,
    expected: &Session,
    repository: &Repository,
    worktree: &Worktree,
) -> Result<()> {
    if !equal(
        &repository_identity::load_record(conn, &expected.project_id)?,
        repository,
    )? || !equal(
        &workspace_lifecycle::binding(conn, &expected.id)?
            .context("Historical workspace binding is required")?,
        worktree,
    )? {
        bail!("Historical repository or workspace proof changed; retained");
    }
    Ok(())
}
fn database_proof(
    conn: &Connection,
    expected: &Session,
    journal: &Journal,
    files: &DatabaseFiles,
    absent: bool,
) -> Result<()> {
    if raw_session(conn, expected)? != journal.raw_session {
        bail!("Raw original session changed; retained");
    }
    bindings(conn, expected, &journal.repository, &journal.worktree)?;
    if absent && text(conn, &format!("workspace_cleanup:{}", expected.id))?.is_some() {
        bail!("Cleanup journal already exists; original bytes retained");
    }
    let busy: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM integrations WHERE state IN ('requested','merging'))",
        [],
        |r| r.get(0),
    )?;
    if busy {
        bail!("An integration is unfinished; retained");
    }
    files.validate_connection(conn)
}
fn filesystem(journal: &Journal) -> Result<()> {
    journal.owner.intent.validate()?;
    journal.repository.validate_directories()?;
    journal.worktree.validate_directories()?;
    for directory in &journal.directories {
        directory.validate()?;
    }
    for named in &journal.administrative {
        named.validate()?;
    }
    journal.iso_home.validate()?;
    journal.iso_state.validate()?;
    Ok(())
}
fn git_proof(journal: &Journal, deadline: Instant) -> Result<()> {
    live(deadline)?;
    filesystem(journal)?;
    journal
        .worktree
        .validate_locked_until(&journal.repository, deadline)?;
    let root = GitReader::original_objects_until(journal.repository.root(), deadline)?;
    let workspace = GitReader::original_objects_until(&journal.owner.intent.path, deadline)?;
    let (invalid, _, truncated) =
        root.status_bytes(&["check-ref-format", &journal.request.target_ref], 4096)?;
    if invalid || truncated {
        bail!("Target is not an exact local ref; retained");
    }
    for reference in [
        &journal.request.target_ref,
        &format!("refs/heads/{}", journal.request.branch),
    ] {
        let (direct, bytes, truncated) =
            root.status_bytes(&["symbolic-ref", "--quiet", reference], 4096)?;
        if !direct || !bytes.is_empty() || truncated {
            bail!("Direct local refs are required; retained");
        }
    }
    if workspace.text(&["rev-parse", "--verify", "HEAD^{commit}"])? != journal.request.expected_head
        || integration::commit(&root, &journal.request.target_ref)?.as_ref()
            != Some(&journal.request.expected_target)
        || workspace.text(&["cat-file", "-t", &journal.owner.base_commit])? != "commit"
    {
        bail!("Original head, baseline or target changed; retained");
    }
    let (not_ancestor, bytes, truncated) = root.status_bytes(
        &[
            "merge-base",
            "--is-ancestor",
            &journal.request.expected_head,
            &journal.request.expected_target,
        ],
        4096,
    )?;
    if not_ancestor || !bytes.is_empty() || truncated {
        bail!("Original head is not integrated; retained");
    }
    let (not_ancestor, bytes, truncated) = root.status_bytes(
        &[
            "merge-base",
            "--is-ancestor",
            &journal.owner.base_commit,
            &journal.request.expected_head,
        ],
        4096,
    )?;
    if not_ancestor || !bytes.is_empty() || truncated {
        bail!("Original creation baseline is not retained in HEAD; retained");
    }
    live(deadline)?;
    filesystem(journal)
}

fn completed(
    conn: &Connection,
    files: &DatabaseFiles,
    expected: &Session,
    repository: &Repository,
    request: &Request,
    raw: &str,
    permit_requested: bool,
) -> Result<Recorded> {
    let (original, _) = original_journal(conn, files, expected, repository, raw, false)?;
    if original.request != *request {
        bail!("Conflicting cleanup journal; original bytes retained");
    }
    match original.phase {
        Phase::Requested if permit_requested => Ok(Recorded::Requested),
        Phase::Forgetting { .. } if permit_requested => Ok(Recorded::Forgetting),
        Phase::Completed { outcome } => Ok(Recorded::AlreadyCompleted(outcome)),
        _ => bail!("Unresolved cleanup intent requires separate recovery; no retry performed"),
    }
}

/// A session changed since its cleanup was recorded only by being removed
/// from the task list or acknowledged (CL8): its archived and attention flags.
fn presentation_only(recorded: &str, current: &str) -> Result<bool> {
    let strip = |raw: &str| -> Result<serde_json::Value> {
        let mut value: serde_json::Value = serde_json::from_str(raw)?;
        let fields = value
            .as_object_mut()
            .context("Session record is not an object")?;
        fields.remove("archived");
        fields.remove("attention");
        Ok(value)
    };
    Ok(strip(recorded)? == strip(current)?)
}

/// The stored journal, checked against the historical session, repository
/// and owner without recapturing today's paths. With `rebase` (CL8), a
/// session since archived or acknowledged is accepted: the journal returned
/// carries its current bytes, and the flag says so.
fn original_journal(
    conn: &Connection,
    files: &DatabaseFiles,
    expected: &Session,
    repository: &Repository,
    raw: &str,
    rebase: bool,
) -> Result<(Journal, bool)> {
    let mut original: Journal = serde_json::from_str(raw)
        .context("Corrupt or unsupported cleanup journal; existing bytes retained")?;
    original.repository.validate_metadata()?;
    original.owner.validate_metadata()?;
    original.worktree.validate_metadata()?;
    original.validate_shape()?;
    files.validate_cleanup_data_identity(&original.owner.intent.data)?;
    // Metadata-only replay must retain the historical repository binding.
    // Matching duplicate owner JSON in the entry is insufficient: both copies
    // could contradict the unchanged original Repository. No path is recaptured.
    let repository_value = serde_json::to_value(repository)?;
    for (name, directory, path) in [
        ("root", &original.owner.intent.root, repository.root()),
        ("common", &original.owner.intent.common, repository.common()),
    ] {
        // RID1: path and inode; the owner can have been captured after a
        // restart renumbered the volume, the repository binding before.
        if directory.path != path
            || repository_value[name]["inode"].as_u64() != Some(directory.inode)
        {
            bail!("Original owner contradicts historical repository identity; retained");
        }
    }
    let stored_session: Session = serde_json::from_str(&original.raw_session)?;
    let request = &original.request;
    if original.version != 1
        || request.session_id != expected.id
        || !equal(&original.repository, repository)?
        || stored_session.id != expected.id
        || stored_session.project_id != expected.project_id
        || stored_session.workspace != expected.workspace
        || stored_session.branch != expected.branch
        || stored_session.base_commit != expected.base_commit
        || stored_session.created_at != expected.created_at
        || original.owner.intent.session_id != expected.id
        || original.owner.intent.project_id != expected.project_id
        || original.owner.intent.path != Path::new(&expected.workspace)
        || original.owner.intent.branch != expected.branch
        || original.owner.base_commit != request.base_commit
        || original.entry.state != WorktreeState::Locked
        || original.entry.path != expected.workspace
        || original.entry.branch != expected.branch
        || original.entry.base_commit != request.base_commit
        || original.entry.extra.get(OWNER_KEY) != Some(&serde_json::to_value(&original.owner)?)
        || !original.worktree.agrees(
            Path::new(&expected.workspace),
            &format!("refs/heads/{}", expected.branch),
        )
    {
        bail!("Conflicting cleanup journal; original bytes retained");
    }
    let current = raw_session(conn, expected)?;
    let rebased = current != original.raw_session;
    if rebased {
        if !(rebase && presentation_only(&original.raw_session, &current)?) {
            bail!("Original raw session bytes changed; cleanup history retained");
        }
        original.raw_session = current;
    }
    bindings(conn, expected, repository, &original.worktree)?;
    Ok((original, rebased))
}

/// Record a new immutable Requested intent. Caller supplies runtime-original
/// DatabaseFiles and historical Session/Repository, never an advisory preview.
/// No operation is advertised until later admission/removal/recovery gates pass.
pub fn record_requested(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
    request: Request,
) -> Result<Recorded> {
    record_until(
        expected,
        repository,
        data,
        files,
        request,
        Instant::now() + Duration::from_secs(30),
        |_| Ok(()),
    )
}

#[derive(Clone, Copy)]
enum Boundary {
    BeforeTransaction,
    BeforeInsert,
    BeforeCommit,
    AfterCommit,
}
fn record_until(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
    request: Request,
    deadline: Instant,
    boundary: impl Fn(Boundary) -> Result<()>,
) -> Result<Recorded> {
    request.validate(&expected)?;
    let key = format!("workspace_cleanup:{}", expected.id);
    let read = open(data, &files, deadline, false)?;
    if let Some(previous) = text(&read, &key)? {
        let result = completed(
            &read,
            &files,
            &expected,
            &repository,
            &request,
            &previous,
            false,
        )?;
        live(deadline)?;
        files.validate_cleanup_files(data)?;
        files.validate_connection(&read)?;
        return Ok(result);
    }
    let raw = raw_session(&read, &expected)?;
    let worktree = workspace_lifecycle::binding(&read, &expected.id)?
        .context("Original historical workspace binding is required; no adoption")?;
    bindings(&read, &expected, &repository, &worktree)?;
    drop(read);
    repository.validate_until(deadline)?;
    let intent = OwnerIntent::capture(
        &expected.id,
        &expected.project_id,
        data,
        repository.root(),
        repository.common(),
    )?;
    let entry = iso_code::restricted::retained_entry(&intent)?
        .context("Original ISO entry is missing; no initialization")?;
    let owner: OwnerRecord = serde_json::from_value(
        entry
            .extra
            .get(OWNER_KEY)
            .context("Original Noon owner is required")?
            .clone(),
    )?;
    let mut comparable = intent;
    comparable.extra = owner.intent.extra.clone();
    // RID1: the same directories by path and inode, whatever the device number.
    if !owner.intent.same_owner(&comparable)
        || owner.base_commit != request.base_commit
        || !worktree.agrees(
            Path::new(&expected.workspace),
            &format!("refs/heads/{}", expected.branch),
        )
    {
        bail!("Original owner or worktree contradicts request; retained");
    }
    files.validate_cleanup_data_identity(&owner.intent.data)?;
    let common = StateLock::acquire_present_checked(
        &repository.common().join("atlas-operation.lock"),
        2000,
        || {
            live(deadline).map_err(lock_error)?;
            owner.intent.validate()?;
            repository.validate_lock()
        },
    )?;
    common.validate_held()?;
    let conn = open(data, &files, deadline, true)?;
    let result = with_owned_locked_checked(
        &owner,
        &entry,
        || {
            live(deadline).map_err(lock_error)?;
            files.validate_connection(&conn).map_err(lock_error)?;
            common.validate_held()?;
            repository.validate_lock()
        },
        |pinned| {
            let operation = || -> Result<Recorded> {
                let iso_home =
                    DirectoryIdentity::capture(&owner.intent.common.path.join("atlas-iso"))?;
                let iso_state = FileProof::capture(&iso_home.path.join("state.json"), 1024 * 1024)?;
                let root_reader = GitReader::original_objects_until(repository.root(), deadline)?;
                let raw_admin = root_reader.bytes(&["rev-parse", "--absolute-git-dir"])?;
                let admin = raw_admin
                    .strip_suffix(b"\n")
                    .context("Incomplete root administration path")?;
                if admin.contains(&b'\n') {
                    bail!("Ambiguous root administration path; retained");
                }
                let root_admin = Path::new(std::str::from_utf8(admin)?);
                let directories = vec![
                    DirectoryIdentity::capture(&owner.intent.path)?,
                    DirectoryIdentity::capture(worktree.git_dir())?,
                    DirectoryIdentity::capture(root_admin)?,
                ];
                let mut administrative = Vec::new();
                for (path, limit) in [
                    (owner.intent.path.join(".git"), 4096),
                    (repository.root().join(".git"), 4096),
                    (root_admin.join("HEAD"), 4096),
                    (root_admin.join("gitdir"), 4096),
                    (root_admin.join("commondir"), 4096),
                    (worktree.git_dir().join("HEAD"), 4096),
                    (worktree.git_dir().join("gitdir"), 4096),
                    (worktree.git_dir().join("commondir"), 4096),
                    (worktree.git_dir().join("locked"), 128),
                    (repository.common().join("packed-refs"), 2 * 1024 * 1024),
                    (repository.common().join(&request.target_ref), 4096),
                    (
                        repository
                            .common()
                            .join(format!("refs/heads/{}", request.branch)),
                        4096,
                    ),
                ] {
                    administrative.push(NamedProof::capture(&path, limit)?);
                }
                if FileProof::capture(&worktree.git_dir().join("locked"), 128)?.digest
                    != format!(
                        "{:x}",
                        Sha256::digest(b"Atlas workspace: retain until explicitly reviewed\n")
                    )
                {
                    bail!("Original Noon retention reason changed; retained");
                }
                let journal = Journal {
                    version: 1,
                    request: request.clone(),
                    raw_session: raw.clone(),
                    repository: repository.clone(),
                    worktree: worktree.clone(),
                    owner: owner.clone(),
                    entry: entry.clone(),
                    directories,
                    administrative,
                    iso_home,
                    iso_state,
                    phase: Phase::Requested,
                };
                let encoded = serde_json::to_string(&journal)?;
                journal.validate_shape()?;
                if encoded.len() > RECORD_LIMIT {
                    bail!("Cleanup journal exceeds existing metadata bound; retained");
                }
                // Shared immutable connection permits the ISO validator and this
                // single synchronous transaction to inspect the same connection.
                // new_unchecked refuses a nested transaction; no RefCell/unsafe alias.
                boundary(Boundary::BeforeTransaction)?;
                live(deadline)?;
                let tx = Transaction::new_unchecked(&conn, TransactionBehavior::Immediate)?;
                database_proof(&tx, &expected, &journal, &files, true)?;
                git_proof(&journal, deadline)?;
                boundary(Boundary::BeforeInsert)?;
                live(deadline)?;
                database_proof(&tx, &expected, &journal, &files, true)?;
                tx.execute(
                    "INSERT INTO metadata(key,value) VALUES(?1,?2)",
                    params![key, encoded],
                )?;
                boundary(Boundary::BeforeCommit)?;
                database_proof(&tx, &expected, &journal, &files, false)?;
                // All SQL and slow Git checks finish before final cheap pins.
                live(deadline)?;
                filesystem(&journal)?;
                pinned()?;
                common.validate_held()?;
                files.validate_cleanup_files(data)?;
                files.validate_connection(&tx)?;
                live(deadline)?;
                tx.commit()?;
                boundary(Boundary::AfterCommit)?;
                filesystem(&journal)?;
                common.validate_held()?;
                files.validate_cleanup_files(data)?;
                files.validate_connection(&conn)?;
                Ok(Recorded::Requested)
            };
            operation().map_err(lock_error)
        },
    )?;
    common.validate_held()?;
    files.validate_connection(&conn)?;
    Ok(result)
}

/// User-confirmed file cleanup. Git/ISO registration, branches and raw history
/// remain as original tombstones; no worktree unlock/prune or global sweep.
/// A Deleting/Uncertain record is never automatically resumed after restart.
pub fn commit(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
    request: Request,
    external_writers_closed: bool,
) -> Result<serde_json::Value> {
    use serde_json::json;
    if !external_writers_closed {
        bail!("Close external editors and terminals until cleanup finishes, then confirm");
    }
    request.validate(&expected)?;
    let full_trace = request.version >= 2;
    let deadline = Instant::now() + Duration::from_secs(30);
    let read = open(data, &files, deadline, false)?;
    let key = format!("workspace_cleanup:{}", expected.id);
    let previous = text(&read, &key)?;
    if let Some(raw) = &previous {
        match completed(&read, &files, &expected, &repository, &request, raw, true)? {
            Recorded::AlreadyCompleted(outcome) => {
                return Ok(
                    json!({"version":1,"session_id":expected.id,"kind":"completed","outcome":outcome,"mutation_performed":false}),
                );
            }
            Recorded::Forgetting => {
                drop(read);
                // Creates the lock if a later cleanup removed it with Atlas's
                // folder; the forget steps tolerate a missing atlas-iso.
                let common = StateLock::acquire_existing_checked(
                    &repository.common().join("atlas-operation.lock"),
                    2000,
                    || {
                        live(deadline).map_err(lock_error)?;
                        repository.validate_lock()
                    },
                )?;
                let conn = open_mode(data, &files, deadline, true, true, false)?;
                return forget_and_complete(
                    &conn,
                    &files,
                    data,
                    &expected,
                    &repository,
                    &key,
                    &common,
                    deadline,
                );
            }
            Recorded::Requested => {}
        }
    }
    drop(read);
    // Build the manifest before Git raw-byte validation, then recheck it after
    // all diagnostics. An old advisory preview is never authority.
    let (preview, manifest) = crate::workspace_cleanup_preview::for_cleanup(
        expected.clone(),
        repository.clone(),
        data,
        files.clone(),
        request.target_ref.clone(),
        previous.clone(),
        full_trace,
        deadline,
    )?;
    if preview["eligible"] != true {
        bail!(
            "{}",
            preview["message"]
                .as_str()
                .unwrap_or("Cleanup evidence unavailable; retained")
        );
    }
    if preview["workspace_head"] != request.expected_head
        || preview["target_commit"] != request.expected_target
    {
        bail!("Workspace HEAD or target changed since confirmation; refresh before cleanup");
    }
    let crate::workspace_cleanup_preview::CleanupAdmission {
        mut tree,
        mut administration,
        disposable_entries,
    } = manifest.context("Fresh cleanup admission proof unavailable")?;
    // Removal checks each manifest entry (rehashing tracked files) and runs
    // the full proof periodically; a large admitted workspace gets time in
    // proportion, up to 15 minutes.
    let deadline = deadline.max(
        Instant::now()
            + (Duration::from_secs(30)
                + Duration::from_millis(8 * tree.len() as u64 + disposable_entries / 2))
            .min(Duration::from_secs(15 * 60)),
    );
    // Recording the outcome always has time of its own, so a removal that ran
    // out of time is recorded as uncertain rather than left in Deleting.
    let record_deadline = deadline + Duration::from_secs(20);
    tree.extend_deadline(deadline);
    administration.extend_deadline(deadline);
    if previous.is_none() {
        record_until(
            expected.clone(),
            repository.clone(),
            data,
            files.clone(),
            request.clone(),
            deadline,
            |_| Ok(()),
        )?;
    }
    let conn = open_mode(data, &files, record_deadline, true, true, false)?;
    let raw = text(&conn, &key)?.context("Original cleanup intent missing")?;
    let mut journal: Journal = serde_json::from_str(&raw)?;
    if !matches!(
        completed(&conn, &files, &expected, &repository, &request, &raw, true)?,
        Recorded::Requested
    ) {
        bail!("Cleanup intent changed; no retry");
    }
    journal.validate_shape()?;
    filesystem(&journal)?;
    let common = StateLock::acquire_present_checked(
        &repository.common().join("atlas-operation.lock"),
        2000,
        || {
            live(deadline).map_err(lock_error)?;
            journal.owner.intent.validate()?;
            repository.validate_lock()
        },
    )?;
    let owner = journal.owner.clone();
    let entry = journal.entry.clone();
    let result = with_owned_locked_files_checked(
        &owner,
        &entry,
        || {
            live(deadline).map_err(lock_error)?;
            files.validate_connection(&conn).map_err(lock_error)?;
            common.validate_held()?;
            repository.validate_lock()
        },
        |pinned| {
            let operation = || -> Result<serde_json::Value> {
                filesystem(&journal)?;
                git_proof(&journal, deadline)?;
                tree.verify()?;
                database_proof(&conn, &expected, &journal, &files, false)?;
                administration.validate()?;
                if text(&conn, &key)?.as_deref() != Some(&raw) {
                    bail!("Cleanup intent changed; retained");
                }
                let deleting = Phase::Deleting {
                    manifest_digest: tree.digest()?,
                };
                journal = transition(
                    &conn,
                    &files,
                    &expected,
                    &journal,
                    &key,
                    &raw,
                    deleting,
                    deadline,
                    || {
                        filesystem(&journal)?;
                        common.validate_held()?;
                        pinned()?;
                        administration.validate()?;
                        Ok(())
                    },
                )?;
                let deleting_raw = serde_json::to_string(&journal)?;
                let removed = tree.remove(|pointer_present| {
                    live(deadline)?;
                    common.validate_held()?;
                    pinned()?;
                    effect_filesystem(&journal, pointer_present, false)?;
                    database_proof(&conn, &expected, &journal, &files, false)?;
                    if text(&conn, &key)?.as_deref() != Some(&deleting_raw) {
                        bail!("Cleanup intent changed; remaining files retained");
                    }
                    files.validate_cleanup_files(data)?;
                    pinned()?;
                    effect_filesystem(&journal, pointer_present, false)?;
                    administration.validate()
                });
                let (phase, result) = match removed {
                    Ok(bytes) if full_trace => (
                        Phase::Forgetting {
                            removed_file_bytes: bytes,
                        },
                        json!({}),
                    ),
                    Ok(bytes) => (
                        Phase::Completed {
                            outcome: CompletedOutcome::Removed,
                        },
                        json!({"version":1,"session_id":expected.id,"kind":"removed","removed_file_bytes":bytes,"mutation_performed":true,"message":"Workspace files removed. Branches and history are retained."}),
                    ),
                    Err(error) => {
                        let reason = format!("{error:#}").chars().take(2048).collect::<String>();
                        (
                            Phase::Uncertain {
                                reason: reason.clone(),
                            },
                            json!({"version":1,"session_id":expected.id,"kind":"needs_attention","mutation_performed":true,"message":reason,"workspace":expected.workspace}),
                        )
                    }
                };
                let fully_removed = matches!(
                    phase,
                    Phase::Completed {
                        outcome: CompletedOutcome::Removed
                    } | Phase::Forgetting { .. }
                );
                transition(
                    &conn,
                    &files,
                    &expected,
                    &journal,
                    &key,
                    &deleting_raw,
                    phase,
                    record_deadline,
                    || {
                        common.validate_held()?;
                        pinned()?;
                        if fully_removed {
                            effect_filesystem(&journal, false, true)?;
                        }
                        // On partial failure, never adopt/relock today's occupant. Only
                        // original source/data/ISO bindings authorize recording uncertainty.
                        owner.intent.validate()?;
                        files.validate_cleanup_files(data)?;
                        Ok(())
                    },
                )?;
                Ok(result)
            };
            operation().map_err(lock_error)
        },
    )?;
    if full_trace && result.get("kind").is_none() {
        // Files removed under the ISO scope; its entry is unchanged until here.
        // Forgetting gets its own time and connection.
        let deadline = Instant::now() + Duration::from_secs(60);
        let conn = open_mode(data, &files, deadline, true, true, false)?;
        return forget_and_complete(
            &conn,
            &files,
            data,
            &expected,
            &repository,
            &key,
            &common,
            deadline,
        );
    }
    Ok(result)
}

/// Largest tracked file CL8 puts back, and the output of one `cat-file` batch.
const RESTORE_FILE_LIMIT: u64 = 256 * 1024 * 1024;
const RESTORE_BATCH_BYTES: u64 = 32 * 1024 * 1024;

/// What finishing an interrupted cleanup does with what it found.
enum Finish {
    /// The workspace folder is gone, or holds only what the deletion left
    /// (Finder's `.DS_Store`, the `.git` link): it goes first.
    Forget { leftovers: bool },
    /// Files are left in the original folder: put the workspace back.
    Readmit,
}

/// CL8: the user's confirmed "Finish Interrupted Cleanup" for a cleanup that
/// stopped while deleting (Deleting or Uncertain) or whose finish stopped
/// (Readmitting, Forgetting). It deletes no file:
/// - the workspace folder is gone, or the deletion left it empty: the folder
///   (if empty) goes, then its Git registration, ISO entry and merged branch,
///   as after a completed cleanup;
/// - files are left in the original folder, with its original Git link: the
///   tracked files of the cleaned HEAD that are missing are written back
///   (never over an existing path) and this cleanup's record is dropped, so the
///   workspace is an ordinary kept one; a new cleanup rechecks everything;
/// - any other folder at that path, or a moved branch: refused, nothing changed.
///
/// The decision is journaled (Readmitting, Forgetting) before any effect and
/// each step skips work already done, so an interrupted finish is completed
/// by finishing again. A session archived or acknowledged since is accepted.
pub fn finish_interrupted(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
) -> Result<serde_json::Value> {
    use serde_json::json;
    let key = format!("workspace_cleanup:{}", expected.id);
    let mut deadline = Instant::now() + Duration::from_secs(60);
    let read = open(data, &files, deadline, false)?;
    let stored = text(&read, &key)?.context("This task has no interrupted cleanup to finish")?;
    let (journal, rebased) =
        original_journal(&read, &files, &expected, &repository, &stored, true)?;
    drop(read);
    let reason = match &journal.phase {
        Phase::Completed { outcome } => {
            return Ok(
                json!({"version":1,"session_id":expected.id,"kind":"completed","outcome":outcome,"mutation_performed":false}),
            );
        }
        Phase::Requested => bail!(
            "This cleanup stopped before deleting anything, so there is nothing to finish; retry it in Workspace Cleanup"
        ),
        Phase::Forgetting { .. } => None,
        Phase::Deleting { .. } => Some("Cleanup was interrupted while deleting files".to_owned()),
        Phase::Uncertain { reason } | Phase::Readmitting { reason } => Some(reason.clone()),
    };
    // Creates the lock if a later cleanup removed it with Noon's folder, as
    // an explicit retry of Forgetting does.
    let common = StateLock::acquire_existing_checked(
        &repository.common().join("atlas-operation.lock"),
        2000,
        || {
            live(deadline).map_err(lock_error)?;
            repository.validate_lock()
        },
    )?;
    common.validate_held()?;
    let conn = open_mode(data, &files, deadline, true, true, true)?;
    let Some(reason) = reason else {
        // Bookkeeping only; its own retry path, after recording a session
        // archived since.
        if rebased {
            transition(
                &conn,
                &files,
                &expected,
                &journal,
                &key,
                &stored,
                journal.phase.clone(),
                deadline,
                || common.validate_held().map_err(anyhow::Error::from),
            )?;
        }
        return forget_and_complete(
            &conn,
            &files,
            data,
            &expected,
            &repository,
            &key,
            &common,
            deadline,
        );
    };
    let workspace = journal.owner.intent.path.clone();
    let original_root = journal.directories[0].clone();
    let pointer = journal.administrative[0].clone();
    let changed_folder = || {
        anyhow::anyhow!(
            "The folder at {} isn't the one Noon was cleaning up, so Noon changed nothing. Move it elsewhere, then finish the cleanup again.",
            workspace.display()
        )
    };
    let finish = match fs::symlink_metadata(&workspace) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            Finish::Forget { leftovers: false }
        }
        Err(error) => return Err(error.into()),
        Ok(meta)
            // RID1: the same folder by inode, whatever the device number now.
            if meta.is_dir() && meta.ino() == original_root.inode =>
        {
            let mut names = Vec::new();
            for item in fs::read_dir(&workspace)? {
                live(deadline)?;
                names.push(item?.file_name());
            }
            names.sort();
            if names
                .iter()
                .all(|n| crate::workspace_cleanup_files::leftover_name(n))
            {
                // Everything else went (the link goes last); what is left
                // is Finder's settings file and perhaps the original link.
                Finish::Forget { leftovers: true }
            } else if !names.iter().any(|n| n == ".git") {
                // Without its link the files can't be put back as a workspace.
                bail!(
                    "Noon changed nothing: {}, and its Git link is gone. Move them out, then finish the cleanup again.",
                    crate::workspace_cleanup_files::describe_entries(&workspace, &names)
                );
            } else {
                Finish::Readmit
            }
        }
        Ok(_) => return Err(changed_folder()),
    };
    let owner = journal.owner.clone();
    let entry = journal.entry.clone();
    let pointer_identity = match &pointer {
        NamedProof::File { file, .. } => Some((file.device, file.inode)),
        _ => None,
    };
    if let Finish::Forget { leftovers } = finish {
        let full_trace = journal.request.version >= 2;
        with_owned_locked_checked(
            &owner,
            &entry,
            || {
                live(deadline).map_err(lock_error)?;
                files.validate_connection(&conn).map_err(lock_error)?;
                common.validate_held()?;
                repository.validate_lock()
            },
            |pinned| {
                let operation = || -> Result<()> {
                    if leftovers {
                        // Only the original folder goes, with nothing but leftovers.
                        original_root.validate().map_err(|_| changed_folder())?;
                        common.validate_held()?;
                        pinned()?;
                        crate::workspace_cleanup_files::remove_leftovers(
                            &original_root,
                            pointer_identity,
                            &|| pointer.validate().map_err(|_| changed_folder()),
                            deadline,
                        )?;
                    }
                    let next = if full_trace {
                        Phase::Forgetting {
                            removed_file_bytes: 0,
                        }
                    } else {
                        Phase::Completed {
                            outcome: CompletedOutcome::Removed,
                        }
                    };
                    transition(
                        &conn,
                        &files,
                        &expected,
                        &journal,
                        &key,
                        &stored,
                        next,
                        deadline,
                        || {
                            match fs::symlink_metadata(&workspace) {
                                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                                _ => {
                                    bail!("The workspace folder exists again; nothing was changed")
                                }
                            }
                            common.validate_held()?;
                            pinned()?;
                            owner.intent.validate()?;
                            files.validate_cleanup_files(data)?;
                            Ok(())
                        },
                    )?;
                    Ok(())
                };
                operation().map_err(lock_error)
            },
        )?;
        diag!(
            "Interrupted cleanup of task {} finished: its workspace folder was gone",
            expected.id
        );
        if full_trace {
            let deadline = Instant::now() + Duration::from_secs(60);
            let conn = open_mode(data, &files, deadline, true, true, false)?;
            return forget_and_complete(
                &conn,
                &files,
                data,
                &expected,
                &repository,
                &key,
                &common,
                deadline,
            );
        }
        return Ok(
            json!({"version":1,"session_id":expected.id,"kind":"removed","removed_file_bytes":0,"mutation_performed":true,"message":"Workspace files were removed. Branches and history are retained."}),
        );
    }

    // Re-admission. Every check that can refuse runs before anything changes.
    let original_link = || -> Result<()> {
        original_root.validate().map_err(|_| changed_folder())?;
        pointer.validate().map_err(|_| changed_folder())
    };
    original_link()?;
    owner.intent.validate()?;
    repository.validate_directories()?;
    journal
        .worktree
        .validate_locked_until(&repository, deadline)?;
    let head = &journal.request.expected_head;
    let reader = GitReader::original_objects_until(&workspace, deadline)?;
    if reader.text(&["rev-parse", "--verify", "HEAD^{commit}"])? != *head {
        bail!("This task's branch moved since its cleanup began, so Noon changed nothing");
    }
    let mut tracked = Vec::new();
    for record in reader
        .bytes(&["ls-tree", "-r", "-z", "--full-tree", head])?
        .split(|b| *b == 0)
        .filter(|x| !x.is_empty())
    {
        let (fields, path) = std::str::from_utf8(record)
            .context("A tracked path isn't UTF-8; nothing was changed")?
            .split_once('\t')
            .context("Invalid HEAD tree evidence")?;
        let parts: Vec<_> = fields.split(' ').collect();
        if parts.len() != 3 || !matches!(parts[0], "100644" | "100755") || parts[1] != "blob" {
            bail!("The task's last commit holds a link or submodule, which Noon can't put back; nothing was changed");
        }
        tracked.push(crate::workspace_cleanup_files::TrackedFile {
            path: PathBuf::from(path),
            executable: parts[0] == "100755",
            oid: crate::review::validate_oid(parts[2])?,
        });
    }
    let missing: Vec<_> =
        crate::workspace_cleanup_files::absent_files(&original_root, &tracked, deadline)?
            .into_iter()
            .map(|index| tracked[index].clone())
            .collect();
    let mut sizes = Vec::with_capacity(missing.len());
    if !missing.is_empty() {
        let oids: Vec<_> = missing.iter().map(|file| file.oid.as_str()).collect();
        let listing = reader.cat_file_batch("--batch-check", &oids, 64 * 1024 * 1024)?;
        let lines: Vec<_> = listing
            .split(|b| *b == b'\n')
            .filter(|x| !x.is_empty())
            .collect();
        if lines.len() != missing.len() {
            bail!("Git couldn't list the files to put back; nothing was changed");
        }
        for (file, line) in missing.iter().zip(lines) {
            let line = std::str::from_utf8(line)?;
            let size = match line.split(' ').collect::<Vec<_>>()[..] {
                [oid, "blob", size] if oid == file.oid => size.parse::<u64>()?,
                _ => bail!(
                    "Git doesn't have {}; nothing was changed",
                    file.path.display()
                ),
            };
            if size > RESTORE_FILE_LIMIT {
                bail!(
                    "{} is too large for Noon to put back; nothing was changed",
                    file.path.display()
                );
            }
            sizes.push(size);
        }
    }
    let total: u64 = sizes.iter().sum();
    deadline = deadline.max(
        Instant::now()
            + (Duration::from_secs(60)
                + Duration::from_millis(8 * missing.len() as u64)
                + Duration::from_secs(total / (64 * 1024 * 1024)))
            .min(Duration::from_secs(15 * 60)),
    );
    let conn = open_mode(data, &files, deadline, true, true, true)?;
    let reader = GitReader::original_objects_until(&workspace, deadline)?;
    let token = journal.request.request_id.clone();
    let restored = with_owned_locked_checked(
        &owner,
        &entry,
        || {
            live(deadline).map_err(lock_error)?;
            files.validate_connection(&conn).map_err(lock_error)?;
            common.validate_held()?;
            repository.validate_lock()
        },
        |pinned| {
            let operation = || -> Result<usize> {
                let held = || -> Result<()> {
                    live(deadline)?;
                    common.validate_held()?;
                    pinned()?;
                    original_link()?;
                    Ok(())
                };
                // Journal the decision before writing anything.
                let mut current = stored.clone();
                let mut journal = journal.clone();
                if rebased || !matches!(journal.phase, Phase::Readmitting { .. }) {
                    journal = transition(
                        &conn,
                        &files,
                        &expected,
                        &journal,
                        &key,
                        &stored,
                        Phase::Readmitting {
                            reason: reason.clone(),
                        },
                        deadline,
                        held,
                    )?;
                    current = serde_json::to_string(&journal)?;
                }
                let mut restored = 0;
                let mut start = 0;
                while start < missing.len() {
                    let mut end = start;
                    let mut bytes = 0;
                    while end < missing.len()
                        && (end == start || bytes + sizes[end] <= RESTORE_BATCH_BYTES)
                    {
                        bytes += sizes[end];
                        end += 1;
                    }
                    held()?;
                    let batch = &missing[start..end];
                    let oids: Vec<_> = batch.iter().map(|file| file.oid.as_str()).collect();
                    let mut output = &reader.cat_file_batch(
                        "--batch",
                        &oids,
                        (bytes + 128 * batch.len() as u64) as usize,
                    )?[..];
                    for file in batch {
                        let newline = output
                            .iter()
                            .position(|b| *b == b'\n')
                            .context("Incomplete Git object output")?;
                        let header = std::str::from_utf8(&output[..newline])?;
                        let size: usize = match header.split(' ').collect::<Vec<_>>()[..] {
                            [oid, "blob", size] if oid == file.oid => size.parse()?,
                            _ => bail!("Unexpected Git object output"),
                        };
                        let content = output
                            .get(newline + 1..newline + 1 + size)
                            .context("Incomplete Git object output")?;
                        if output.get(newline + 1 + size) != Some(&b'\n') {
                            bail!("Unexpected Git object output");
                        }
                        output = &output[newline + 2 + size..];
                        held()?;
                        if crate::workspace_cleanup_files::restore_file(
                            &original_root,
                            file,
                            content,
                            &token,
                        )? {
                            restored += 1;
                        }
                    }
                    start = end;
                }
                held()?;
                if !crate::workspace_cleanup_files::absent_files(
                    &original_root,
                    &tracked,
                    deadline,
                )?
                .is_empty()
                {
                    bail!("Some files couldn't be put back; finish the cleanup again");
                }
                // Drop the record: the workspace is an ordinary kept one again.
                live(deadline)?;
                files.validate_connection(&conn)?;
                let tx = Transaction::new_unchecked(&conn, TransactionBehavior::Immediate)?;
                database_proof(&tx, &expected, &journal, &files, false)?;
                if tx.execute(
                    "DELETE FROM metadata WHERE key=?1 AND value=?2",
                    params![key, current],
                )? != 1
                {
                    bail!("Cleanup journal changed; nothing more was changed");
                }
                held()?;
                files.validate_cleanup_data_identity(&journal.owner.intent.data)?;
                files.validate_cleanup_files(data)?;
                files.validate_connection(&tx)?;
                tx.commit()?;
                Ok(restored)
            };
            operation().map_err(lock_error)
        },
    )?;
    diag!(
        "Interrupted cleanup of task {} finished: workspace kept, {restored} files put back",
        expected.id
    );
    Ok(
        json!({"version":1,"session_id":expected.id,"kind":"readmitted","restored_files":restored,
        "mutation_performed":true,
        "message":"The workspace is kept again with its files from its last commit. Workspace Cleanup can check it again."}),
    )
}

/// The Forgetting phase: with the files gone, remove the task's worktree
/// registration, its ISO entry and (if merged and not checked out anywhere)
/// its branch, then record the outcome. Each step skips work already done.
#[allow(clippy::too_many_arguments)] // Original record, locks and connection.
fn forget_and_complete(
    conn: &Connection,
    files: &DatabaseFiles,
    data: &Path,
    expected: &Session,
    repository: &Repository,
    key: &str,
    common: &StateLock,
    deadline: Instant,
) -> Result<serde_json::Value> {
    use serde_json::json;
    let raw = text(conn, key)?.context("Cleanup record missing")?;
    let journal: Journal = serde_json::from_str(&raw)?;
    journal.validate_shape()?;
    let Phase::Forgetting { removed_file_bytes } = journal.phase else {
        bail!("Cleanup is not removing its bookkeeping; no change");
    };
    if journal.request.version < 2 {
        bail!("Only full cleanup removes Git bookkeeping; retained");
    }
    let held = || -> Result<()> {
        live(deadline)?;
        common.validate_held()?;
        journal.owner.intent.validate()?;
        repository.validate_directories()?;
        files.validate_cleanup_files(data)?;
        match fs::symlink_metadata(&journal.owner.intent.path) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
            _ => bail!("The workspace folder exists again; bookkeeping retained"),
        }
    };
    held()?;
    database_proof(conn, expected, &journal, files, false)?;
    // 1. The worktree registration, only Atlas's own: its locked reason and
    //    pointers are the ones recorded before deletion.
    let git_dir = journal.worktree.git_dir().to_owned();
    let worktrees = repository.common().join("worktrees");
    if git_dir.parent() != Some(worktrees.as_path()) {
        bail!("Unexpected registration location; retained");
    }
    if fs::symlink_metadata(&git_dir).is_ok() {
        // The folder is the one recorded before deletion (same inode). An
        // interrupted earlier forget may already have removed some pointers;
        // those still present must be the recorded ones.
        journal.directories[1].validate()?;
        for proof in &journal.administrative[5..9] {
            if let NamedProof::File { file, .. } = proof {
                if fs::symlink_metadata(&file.path).is_err() {
                    continue;
                }
            }
            proof.validate()?;
        }
        held()?;
        let parent = DirectoryIdentity::capture(&worktrees)?;
        // On the common Git directory's volume, both seen now (RID1: a stored
        // device number can be an earlier boot's).
        if parent.device != DirectoryIdentity::capture(repository.common())?.device {
            bail!("Registration parent is on another volume; retained");
        }
        crate::workspace_cleanup_files::remove_folder(
            &parent,
            git_dir.file_name().context("Registration name missing")?,
            deadline,
        )?;
        // As `git worktree prune` does: an empty registrations folder goes too.
        let _ = fs::remove_dir(&worktrees);
    }
    // 2. The ISO entry.
    held()?;
    iso_code::restricted::forget_cleaned(&journal.owner, &journal.entry, || {
        held().map_err(lock_error)
    })?;
    // 3. The branch, only if it still names the cleaned HEAD, that HEAD is in
    //    the target today, and no worktree has it checked out.
    held()?;
    let branch_retained = forget_branch(&journal, repository, deadline)?;
    held()?;
    let outcome = CompletedOutcome::RemovedAll {
        removed_file_bytes,
        branch_retained: branch_retained.clone(),
    };
    transition(
        conn,
        files,
        expected,
        &journal,
        key,
        &raw,
        Phase::Completed { outcome },
        deadline,
        held,
    )?;
    // A removed project's last cleanup also takes Atlas's folder and lock out
    // of the repository's .git once no Atlas workspace is registered there.
    if text(conn, &format!("removed_project:{}", expected.project_id))?.is_some()
        && !cleanup_unfinished(conn, &expected.project_id)?
    {
        let _ = forget_repository(repository, Some(common));
    }
    let message = match &branch_retained {
        None => "Workspace removed, with its branch and Git registration. Task history is kept.".to_owned(),
        Some(reason) => format!("Workspace and its Git registration removed. Its branch was kept: {reason}. Task history is kept."),
    };
    Ok(
        json!({"version":1,"session_id":expected.id,"kind":"removed","removed_file_bytes":removed_file_bytes,
        "branch_deleted":branch_retained.is_none(),"mutation_performed":true,"message":message}),
    )
}

/// Whether a task of this project has a cleanup that hasn't completed: its
/// journal and lock must stay until it is retried (CL3 review).
pub(crate) fn cleanup_unfinished(conn: &Connection, project_id: &str) -> Result<bool> {
    let mut statement = conn.prepare(
        "SELECT m.value FROM metadata m JOIN sessions s ON m.key = 'workspace_cleanup:' || s.id \
         WHERE s.project_id = ?1",
    )?;
    let rows = statement.query_map([project_id], |r| r.get::<_, String>(0))?;
    for raw in rows {
        let unfinished = match serde_json::from_str::<Journal>(&raw?) {
            Ok(journal) => !matches!(journal.phase, Phase::Completed { .. }),
            Err(_) => true,
        };
        if unfinished {
            return Ok(true);
        }
    }
    Ok(false)
}

/// CL3: once no Atlas workspace is registered in a repository (by any Atlas),
/// remove the `atlas-iso` folder and `atlas-operation.lock` Atlas keeps in its
/// `.git`. Holds (or briefly takes) the operation lock; a waiter on the removed
/// lock file fails its identity check rather than sharing it. Returns whether
/// anything was removed; anything still registered keeps both.
pub(crate) fn forget_repository(repository: &Repository, held: Option<&StateLock>) -> Result<bool> {
    repository.validate_directories()?;
    let lock_path = repository.common().join("atlas-operation.lock");
    if fs::symlink_metadata(&lock_path).is_err()
        && fs::symlink_metadata(repository.common().join("atlas-iso")).is_err()
    {
        return Ok(false);
    }
    let acquired;
    let common = match held {
        Some(lock) => lock,
        None => {
            acquired =
                StateLock::acquire_present_checked(&lock_path, 300, || repository.validate_lock())?;
            &acquired
        }
    };
    common.validate_held()?;
    let removed_home =
        iso_code::restricted::remove_empty_home(&repository.common_identity(), || {
            common.validate_held()?;
            repository.validate_lock()
        })?;
    if !removed_home && fs::symlink_metadata(repository.common().join("atlas-iso")).is_ok() {
        return Ok(false);
    }
    common.validate_held()?;
    fs::remove_file(&lock_path)?;
    Ok(true)
}

/// Delete the task branch when safe; otherwise say why it was kept.
fn forget_branch(
    journal: &Journal,
    repository: &Repository,
    deadline: Instant,
) -> Result<Option<String>> {
    let root = GitReader::original_objects_until(repository.root(), deadline)?;
    let reference = format!("refs/heads/{}", journal.request.branch);
    if journal.request.target_ref == reference {
        return Ok(Some("it was its own target".into()));
    }
    let Some(current) = integration::commit(&root, &reference)? else {
        let (missing, _, _) =
            root.status_bytes(&["show-ref", "--verify", "--quiet", &reference], 4096)?;
        return Ok(if missing {
            None
        } else {
            Some("it doesn't point to a commit".into())
        });
    };
    if current != journal.request.expected_head {
        return Ok(Some(
            "it has commits made after cleanup was confirmed".into(),
        ));
    }
    let (symbolic, _, truncated) =
        root.status_bytes(&["symbolic-ref", "--quiet", &reference], 4096)?;
    if !symbolic || truncated {
        return Ok(Some("it is a link to another branch".into()));
    }
    let Some(target) = integration::commit(&root, &journal.request.target_ref)? else {
        return Ok(Some("the branch it was merged into is gone".into()));
    };
    let (unmerged, _, truncated) =
        root.status_bytes(&["merge-base", "--is-ancestor", &current, &target], 4096)?;
    if unmerged || truncated {
        return Ok(Some(
            "its work is no longer in the branch it was merged into".into(),
        ));
    }
    // Its work must stay reachable from some other ref after the deletion.
    let containing = root.bytes(&[
        "for-each-ref",
        "--format=%(refname)",
        "--contains",
        &current,
    ])?;
    if !String::from_utf8_lossy(&containing)
        .lines()
        .any(|name| !name.is_empty() && name != reference)
    {
        return Ok(Some("no other branch contains its work".into()));
    }
    let listing = root.bytes(&["worktree", "list", "--porcelain", "-z"])?;
    let checked_out = format!("branch {reference}");
    if listing
        .split(|b| *b == 0)
        .any(|field| field == checked_out.as_bytes())
    {
        return Ok(Some("it is checked out in another worktree".into()));
    }
    match root.status_bytes(
        &["update-ref", "--no-deref", "-d", &reference, &current],
        4096,
    ) {
        Ok((false, _, false)) => Ok(None),
        Ok(_) => Ok(Some("Git didn't delete it".into())),
        Err(error) => Ok(Some(format!(
            "Git didn't delete it ({})",
            format!("{error:#}").chars().take(200).collect::<String>()
        ))),
    }
}

// Skip only the exact self-removed .git pointer and workspace root. Every
// remaining original source/ref/admin/ISO fingerprint is still required.
fn effect_filesystem(journal: &Journal, pointer_present: bool, root_removed: bool) -> Result<()> {
    journal.owner.intent.validate()?;
    journal.repository.validate_directories()?;
    for directory in &journal.directories {
        if root_removed && directory.path == journal.owner.intent.path {
            match fs::symlink_metadata(&directory.path) {
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                _ => bail!("Workspace absence unproven; outcome uncertain"),
            }
        } else {
            directory.validate()?;
        }
    }
    for proof in &journal.administrative {
        if let NamedProof::File { file, .. } = proof {
            if !pointer_present && file.path == journal.owner.intent.path.join(".git") {
                match fs::symlink_metadata(&file.path) {
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                    _ => bail!("Workspace pointer unexpectedly reappeared; retained"),
                }
            }
        }
        proof.validate()?;
    }
    journal.iso_home.validate()?;
    journal.iso_state.validate()?;
    Ok(())
}
#[allow(clippy::too_many_arguments)] // Fixed original record and its narrow CAS transition.
fn transition(
    conn: &Connection,
    files: &DatabaseFiles,
    expected: &Session,
    journal: &Journal,
    key: &str,
    previous: &str,
    phase: Phase,
    deadline: Instant,
    validate: impl Fn() -> Result<()>,
) -> Result<Journal> {
    let mut next = journal.clone();
    next.phase = phase;
    let encoded = serde_json::to_string(&next)?;
    if encoded.len() > RECORD_LIMIT {
        bail!("Cleanup outcome exceeds metadata limit; original retained");
    }
    live(deadline)?;
    files.validate_connection(conn)?;
    let tx = Transaction::new_unchecked(conn, TransactionBehavior::Immediate)?;
    database_proof(&tx, expected, journal, files, false)?;
    if tx.execute(
        "UPDATE metadata SET value=?1 WHERE key=?2 AND value=?3",
        params![encoded, key, previous],
    )? != 1
    {
        bail!("Cleanup journal changed; no effect retry");
    }
    validate()?;
    live(deadline)?;
    files.validate_cleanup_data_identity(&journal.owner.intent.data)?;
    files.validate_connection(&tx)?;
    tx.commit()?;
    Ok(next)
}

/// Whether a full-trace cleanup removed this task's workspace and its Git
/// bookkeeping (CL5): only then may its record be deleted for good.
pub fn fully_removed(conn: &Connection, session_id: &str) -> Result<bool> {
    let Some(raw) = text(conn, &format!("workspace_cleanup:{session_id}"))? else {
        return Ok(false);
    };
    let journal: Journal = serde_json::from_str(&raw)
        .context("Cleanup record unreadable; preserve workspace and record")?;
    journal.validate_shape()?;
    Ok(journal.request.session_id == session_id
        && matches!(
            journal.phase,
            Phase::Completed {
                outcome: CompletedOutcome::RemovedAll { .. }
            }
        ))
}

/// Historical status only; neither missing paths nor a stored phase authorize
/// deletion or automatic recovery. Corrupt/new records are never overwritten.
pub fn status(conn: &Connection, session_id: &str) -> Result<serde_json::Value> {
    use serde_json::json;
    uuid::Uuid::parse_str(session_id)?;
    let Some(raw) = text(conn, &format!("workspace_cleanup:{session_id}"))? else {
        return Ok(json!({"kind":"not_requested"}));
    };
    let journal: Journal = serde_json::from_str(&raw)
        .context("Cleanup record unreadable; preserve workspace and record")?;
    journal.validate_shape()?;
    if journal.request.session_id != session_id {
        bail!("Cleanup history identity contradicts session");
    }
    // CL8: an interrupted deletion can be finished on the user's confirmation.
    let finishable = matches!(
        journal.phase,
        Phase::Deleting { .. } | Phase::Uncertain { .. } | Phase::Readmitting { .. }
    );
    let (kind,message)=match journal.phase {
        Phase::Requested=>("requested","No deletion has started. Explicitly retry the original confirmation after refreshing.".to_owned()),
        Phase::Deleting{..}=>("needs_attention","Cleanup was interrupted while deleting this workspace's files, or is still deleting them. The remaining files are kept and Noon won't retry by itself.".to_owned()),
        Phase::Readmitting{..}=>("needs_attention","Finishing an interrupted cleanup didn't complete. The workspace's files are kept; finish it again.".to_owned()),
        Phase::Forgetting{..}=>("finishing","Workspace files were removed, but removing its Git registration and branch didn't finish. Clean up again to finish.".to_owned()),
        Phase::Completed{outcome:CompletedOutcome::RemovedAll{branch_retained:None,..}}=>("removed","Workspace removed, with its branch and Git registration. Task history is kept.".to_owned()),
        Phase::Completed{outcome:CompletedOutcome::RemovedAll{branch_retained:Some(reason),..}}=>("removed",format!("Workspace and its Git registration removed. Its branch was kept: {reason}.")),
        Phase::Uncertain{reason}=>("needs_attention",reason),
        // An R1 (version 1) cleanup kept the Git registration, ISO entry and
        // branch: the task isn't fully cleaned up, so it can't be deleted.
        Phase::Completed{outcome:CompletedOutcome::Removed}=>("files_removed","Workspace files were removed by an earlier version of Noon; its Git registration and branch remain.".to_owned()),
        Phase::Completed{outcome:CompletedOutcome::Retained{reason}}=>("retained",reason),
    };
    Ok(
        json!({"version":1,"session_id":session_id,"kind":kind,"message":message,"workspace":journal.request.workspace,"request":journal.request,"cleanup_authorized":false,"finishable":finishable}),
    )
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::database::Database;
    use std::{collections::BTreeMap, os::unix::fs::symlink, process::Command};

    // Direct permitted table reads, with no view/trigger/CTE origin. Three
    // fixture metadata rows raised to twenty ensure the VM itself is bounded.
    fn long_query() -> String {
        format!(
            "SELECT count(*) FROM {}",
            (0..20)
                .map(|n| format!("metadata m{n}"))
                .collect::<Vec<_>>()
                .join(" CROSS JOIN ")
        )
    }

    struct Fixture {
        _home: tempfile::TempDir,
        root: PathBuf,
        data: PathBuf,
        db: Database,
        files: DatabaseFiles,
        repository: Repository,
        worktree: Worktree,
        session: Session,
        request: Request,
    }
    fn git(root: &Path, args: &[&str]) -> String {
        let output = Command::new("git")
            .arg("-C")
            .arg(root)
            .args(args)
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("GIT_AUTHOR_NAME", "Journal fixture")
            .env("GIT_AUTHOR_EMAIL", "fixture@invalid")
            .env("GIT_COMMITTER_NAME", "Journal fixture")
            .env("GIT_COMMITTER_EMAIL", "fixture@invalid")
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "git {args:?}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8(output.stdout)
            .unwrap()
            .trim_end_matches('\n')
            .into()
    }
    impl Fixture {
        fn new() -> Self {
            Self::with_linked_root(false)
        }

        fn with_linked_root(linked: bool) -> Self {
            let temp = std::env::var_os("ATLAS_TEST_TMPDIR")
                .map(PathBuf::from)
                .unwrap_or_else(|| {
                    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                        .parent()
                        .unwrap()
                        .join("build")
                });
            fs::create_dir_all(&temp).unwrap();
            let home = tempfile::Builder::new()
                .prefix("journal-")
                .tempdir_in(temp)
                .unwrap();
            let mut root = home.path().join("repo");
            let data = home.path().join("data");
            fs::create_dir(&root).unwrap();
            fs::create_dir_all(data.join("workspaces")).unwrap();
            git(&root, &["init", "-b", "main"]);
            fs::write(root.join("README"), b"original committed content\n").unwrap();
            git(&root, &["add", "README"]);
            git(&root, &["commit", "-m", "original"]);
            let common_dir = root.join(".git");
            if linked {
                let linked_root = home.path().join("linked-project");
                git(
                    &root,
                    &[
                        "worktree",
                        "add",
                        "-b",
                        "linked-project",
                        linked_root.to_str().unwrap(),
                    ],
                );
                root = linked_root;
            }
            let repository = Repository::capture(&root, &common_dir).unwrap();
            let session_id = uuid::Uuid::new_v4().to_string();
            let project_id = uuid::Uuid::new_v4().to_string();
            let intent =
                OwnerIntent::capture(&session_id, &project_id, &data, &root, repository.common())
                    .unwrap();
            let common = repository.locked().unwrap();
            iso_code::Manager::create_owned(intent.clone()).unwrap();
            drop(common);
            let worktree = Worktree::capture(
                &repository,
                &intent.path,
                &format!("refs/heads/{}", intent.branch),
            )
            .unwrap();
            let base = git(&root, &["rev-parse", "HEAD"]);
            let session: Session = serde_json::from_value(serde_json::json!({
                "id":session_id,"project_id":project_id,"title":"Original title", "provider":"fixture",
                "program":"/usr/bin/true","args":[],"workspace":intent.path,"branch":intent.branch,
                "state":"stopped","created_at":123,"exit_code":0,"error":null,"attention":false,
                "base_commit":base,"archived":false
            })).unwrap();
            let db = Database::open(&data.join("atlas.sqlite3")).unwrap();
            db.0.execute(
                "INSERT INTO projects(id,name,path,common_dir) VALUES(?1,'Original project',?2,?3)",
                params![project_id, root.to_str(), repository.common().to_str()],
            )
            .unwrap();
            let mut raw = serde_json::to_value(&session).unwrap();
            raw["future_unknown"] = serde_json::json!({"nested":["retain",23]});
            let raw = format!("  {}\n\n", serde_json::to_string_pretty(&raw).unwrap());
            db.0.execute(
                "INSERT INTO sessions(id,project_id,data) VALUES(?1,?2,?3)",
                params![session_id, project_id, raw],
            )
            .unwrap();
            for (key, value) in [
                (
                    format!("repository_identity:{project_id}"),
                    serde_json::to_string(&repository).unwrap(),
                ),
                (
                    format!("worktree_identity:{session_id}"),
                    serde_json::to_string(&worktree).unwrap(),
                ),
                ("unrelated".into(), "  exact unrelated bytes\n".into()),
            ] {
                db.0.execute(
                    "INSERT INTO metadata(key,value) VALUES(?1,?2)",
                    params![key, value],
                )
                .unwrap();
            }
            db.0.execute("INSERT INTO drafts(id,project_id,title,provider,created_at) VALUES('draft',?1,'Preserve draft','fixture',77)", [&project_id]).unwrap();
            db.0.execute("INSERT INTO events(session_id,at,state,detail) VALUES(?1,123,'stopped','original event')", [&session_id]).unwrap();
            db.0.execute(
                "INSERT INTO output(session_id,bytes) VALUES(?1,?2)",
                params![session_id, b"original output\0\xff".as_slice()],
            )
            .unwrap();
            db.0.execute("INSERT INTO integrations(request_id,session_id,project_id,target_ref,expected_source,expected_target,skip_hooks,state,created_at,updated_at) VALUES('prior',?1,?2,'refs/heads/main',?3,?3,0,'completed',101,102)", params![session_id,project_id,base]).unwrap();
            let files = DatabaseFiles::capture(&db.0, &data).unwrap();
            let request = Request {
                version: 1,
                request_id: uuid::Uuid::new_v4().to_string(),
                confirmed: true,
                session_id: session_id.clone(),
                workspace: session.workspace.clone(),
                branch: session.branch.clone(),
                base_commit: base.clone(),
                expected_head: base.clone(),
                target_ref: "refs/heads/main".into(),
                expected_target: base,
            };
            Self {
                _home: home,
                root,
                data,
                db,
                files,
                repository,
                worktree,
                session,
                request,
            }
        }
        fn key(&self) -> String {
            format!("workspace_cleanup:{}", self.session.id)
        }
        fn record(&self) -> Result<Recorded> {
            record_requested(
                self.session.clone(),
                self.repository.clone(),
                &self.data,
                self.files.clone(),
                self.request.clone(),
            )
        }
        fn boundary(&self, operation: impl Fn(Boundary) -> Result<()>) -> Result<Recorded> {
            record_until(
                self.session.clone(),
                self.repository.clone(),
                &self.data,
                self.files.clone(),
                self.request.clone(),
                Instant::now() + Duration::from_secs(30),
                operation,
            )
        }
        fn stored(&self) -> Option<String> {
            text(&self.db.0, &self.key()).unwrap()
        }
        fn set_record(&self, value: &str) {
            self.db
                .0
                .execute(
                    "INSERT OR REPLACE INTO metadata(key,value) VALUES(?1,?2)",
                    params![self.key(), value],
                )
                .unwrap();
        }
        fn tables(&self) -> BTreeMap<String, Vec<Vec<rusqlite::types::Value>>> {
            let mut result = BTreeMap::new();
            for table in [
                "sessions",
                "metadata",
                "projects",
                "drafts",
                "events",
                "output",
                "integrations",
            ] {
                let sql = if table == "metadata" {
                    "SELECT * FROM metadata WHERE key<>?1 ORDER BY rowid".into()
                } else {
                    format!("SELECT * FROM {table} WHERE ?1 IS NOT NULL ORDER BY rowid")
                };
                let mut statement = self.db.0.prepare(&sql).unwrap();
                let columns = statement.column_count();
                let rows = statement
                    .query_map([self.key()], |row| {
                        (0..columns).map(|i| row.get(i)).collect()
                    })
                    .unwrap()
                    .map(|r| r.unwrap())
                    .collect();
                result.insert(table.into(), rows);
            }
            result
        }
        fn unchanged(
            &self,
            before: &BTreeMap<String, Vec<Vec<rusqlite::types::Value>>>,
            iso: &[u8],
        ) {
            assert_eq!(&self.tables(), before);
            assert_eq!(
                fs::read(self.repository.common().join("atlas-iso/state.json")).unwrap(),
                iso
            );
            assert_eq!(
                fs::read(Path::new(&self.session.workspace).join("README")).unwrap(),
                b"original committed content\n"
            );
            assert_eq!(
                git(&self.root, &["rev-parse", "refs/heads/main"]),
                self.request.expected_target
            );
            assert_eq!(
                git(Path::new(&self.session.workspace), &["rev-parse", "HEAD"]),
                self.request.expected_head
            );
            assert_eq!(
                fs::read(self.worktree.git_dir().join("locked")).unwrap(),
                b"Atlas workspace: retain until explicitly reviewed\n"
            );
            self.files.validate_cleanup_files(&self.data).unwrap();
        }
    }

    #[test]
    fn durable_requested_preserves_exact_history_unknown_session_and_original_state() {
        let f = Fixture::new();
        let before = f.tables();
        let iso = fs::read(f.repository.common().join("atlas-iso/state.json")).unwrap();
        assert_eq!(f.record().unwrap(), Recorded::Requested);
        let stored = f.stored().unwrap();
        let journal: Journal = serde_json::from_str(&stored).unwrap();
        assert_eq!(journal.phase, Phase::Requested);
        assert!(journal.raw_session.starts_with("  {\n"));
        assert!(journal.raw_session.contains("future_unknown"));
        assert!(journal.raw_session.ends_with("\n\n"));
        assert!(f.record().unwrap_err().to_string().contains("Unresolved"));
        assert_eq!(f.stored().unwrap(), stored);
        f.unchanged(&before, &iso);
        // Fresh read-only handle observes the committed WAL record, not an
        // uncommitted connection-local result. It performs no startup recovery.
        let reopened = Connection::open_with_flags(
            f.data.join("atlas.sqlite3"),
            OpenFlags::SQLITE_OPEN_READ_ONLY,
        )
        .unwrap();
        DatabaseFiles::preserve_sidecars(&reopened).unwrap();
        assert_eq!(text(&reopened, &f.key()).unwrap().unwrap(), stored);
        drop(reopened);
        // The acceptance launcher can retain this already-verified private
        // fixture for actual old/new runtime history round trips. No wire
        // method or shipping export path is introduced.
        if let Some(destination) = std::env::var_os("ATLAS_JOURNAL_FIXTURE_MANIFEST") {
            let destination = PathBuf::from(destination);
            let build = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .ancestors()
                .find(|p| p.file_name().is_some_and(|n| n == "build"))
                .map(Path::to_path_buf)
                .unwrap_or_else(|| {
                    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                        .parent()
                        .unwrap()
                        .join("build")
                });
            assert!(destination.starts_with(build));
            fs::write(destination, serde_json::to_vec_pretty(&serde_json::json!({"data":f.data,"session":f.session,"request":f.request,"journal":stored})).unwrap()).unwrap();
            let retained = f._home.keep();
            assert_eq!(retained, f.data.parent().unwrap());
        }
    }

    #[test]
    fn completed_replay_is_readonly_without_workspace_iso_or_common_lock() {
        let f = Fixture::new();
        f.record().unwrap();
        let mut journal: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
        // Only a fixture creates Completed. This slice has no completion writer.
        journal.phase = Phase::Completed {
            outcome: CompletedOutcome::Retained {
                reason: "original result".into(),
            },
        };
        let original = serde_json::to_string_pretty(&journal).unwrap();
        f.set_record(&original);
        let before = f.tables();
        fs::rename(
            Path::new(&f.session.workspace),
            f.data.join("retained-workspace"),
        )
        .unwrap();
        fs::rename(
            f.repository.common().join("atlas-iso"),
            f.repository.common().join("retained-iso"),
        )
        .unwrap();
        fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
        f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
        assert_eq!(
            f.record().unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Retained {
                reason: "original result".into()
            })
        );
        assert_eq!(f.stored().unwrap(), original);
        assert_eq!(f.tables(), before);
        assert!(!f.repository.common().join("atlas-iso").exists());
        assert!(!f.repository.common().join("atlas-operation.lock").exists());
        assert!(!Path::new(&f.session.workspace).exists());
        f.db.0.execute_batch("ROLLBACK").unwrap();
    }

    #[test]
    fn conflicting_unknown_corrupt_oversized_and_unresolved_records_preserve_bytes() {
        let f = Fixture::new();
        f.record().unwrap();
        let original = f.stored().unwrap();
        let mut variants = vec![
            "broken json".into(),
            "x".repeat(RECORD_LIMIT + 1),
            original.clone(),
        ];
        for field in ["version", "request", "phase", "unknown"] {
            let mut value: serde_json::Value = serde_json::from_str(&original).unwrap();
            match field {
                "version" => value["version"] = 2.into(),
                "request" => {
                    value["request"]["request_id"] = uuid::Uuid::new_v4().to_string().into()
                }
                "phase" => value["phase"] = serde_json::json!({"phase":"future"}),
                _ => value["unknown"] = true.into(),
            }
            variants.push(serde_json::to_string(&value).unwrap());
        }
        for value in variants {
            f.set_record(&value);
            assert!(f.record().is_err());
            let raw: String =
                f.db.0
                    .query_row("SELECT value FROM metadata WHERE key=?1", [f.key()], |r| {
                        r.get(0)
                    })
                    .unwrap();
            assert_eq!(raw, value);
        }
    }

    #[test]
    fn missing_confirmation_active_or_changed_session_and_missing_history_refuse() {
        for case in ["confirm", "running", "title", "base", "binding", "large"] {
            let mut f = Fixture::new();
            match case {
                "confirm" => f.request.confirmed = false,
                "binding" => {
                    f.db.0
                        .execute(
                            "DELETE FROM metadata WHERE key=?1",
                            [format!("worktree_identity:{}", f.session.id)],
                        )
                        .unwrap();
                }
                _ => {
                    let raw: String =
                        f.db.0
                            .query_row(
                                "SELECT data FROM sessions WHERE id=?1",
                                [&f.session.id],
                                |r| r.get(0),
                            )
                            .unwrap();
                    let mut raw: serde_json::Value = serde_json::from_str(&raw).unwrap();
                    match case {
                        "running" => raw["state"] = "running".into(),
                        "title" => raw["title"] = "changed".into(),
                        "base" => raw["base_commit"] = "a".repeat(40).into(),
                        _ => raw["future_unknown"] = "x".repeat(RECORD_LIMIT).into(),
                    }
                    f.db.0
                        .execute(
                            "UPDATE sessions SET data=?1 WHERE id=?2",
                            params![serde_json::to_string(&raw).unwrap(), f.session.id],
                        )
                        .unwrap();
                }
            }
            let before = f.tables();
            assert!(f.record().is_err(), "{case}");
            assert!(f.stored().is_none(), "{case}");
            assert_eq!(f.tables(), before, "{case}");
        }
    }

    #[test]
    fn foreign_owner_manual_git_lock_symbolic_or_moving_target_refuse() {
        for case in ["owner", "manual", "symbolic", "target"] {
            let f = Fixture::new();
            match case {
                "owner" => {
                    let state = f.repository.common().join("atlas-iso/state.json");
                    let mut value: serde_json::Value =
                        serde_json::from_slice(&fs::read(&state).unwrap()).unwrap();
                    value["active_worktrees"][&f.session.branch][OWNER_KEY]["project_id"] =
                        uuid::Uuid::new_v4().to_string().into();
                    fs::write(state, serde_json::to_vec(&value).unwrap()).unwrap();
                }
                "manual" => {
                    fs::write(f.worktree.git_dir().join("locked"), b"human retention\n").unwrap()
                }
                "symbolic" => {
                    git(
                        &f.root,
                        &[
                            "symbolic-ref",
                            "refs/heads/main",
                            &format!("refs/heads/{}", f.session.branch),
                        ],
                    );
                }
                _ => {
                    git(
                        &f.root,
                        &["commit", "--allow-empty", "-m", "changed target"],
                    );
                }
            }
            let before = f.tables();
            assert!(f.record().is_err(), "{case}");
            assert!(f.stored().is_none());
            assert_eq!(f.tables(), before);
        }
    }

    #[test]
    fn missing_symlinked_hardlinked_common_and_iso_locks_are_never_recreated() {
        for name in ["atlas-operation.lock", "atlas-iso/state.lock"] {
            for kind in ["missing", "symlink", "hardlink"] {
                let f = Fixture::new();
                let path = f.repository.common().join(name);
                let original = path.with_extension("original");
                fs::rename(&path, &original).unwrap();
                match kind {
                    "symlink" => symlink(&original, &path).unwrap(),
                    "hardlink" => fs::hard_link(&original, &path).unwrap(),
                    _ => {}
                }
                let before = f.tables();
                assert!(f.record().is_err(), "{name} {kind}");
                assert!(f.stored().is_none());
                assert_eq!(f.tables(), before);
                if kind == "missing" {
                    assert!(fs::symlink_metadata(path).is_err());
                }
            }
        }
    }

    #[test]
    fn database_family_replacements_symlinks_and_hardlinks_refuse_preserving_sentinels() {
        for suffix in ["", "-wal", "-shm"] {
            for kind in ["replacement", "symlink", "hardlink", "missing"] {
                let f = Fixture::new();
                let path = f.data.join(format!("atlas.sqlite3{suffix}"));
                let original = path.with_extension("original");
                fs::rename(&path, &original).unwrap();
                match kind {
                    "replacement" => fs::write(&path, b"replacement sentinel").unwrap(),
                    "symlink" => symlink(&original, &path).unwrap(),
                    "hardlink" => fs::hard_link(&original, &path).unwrap(),
                    _ => {}
                }
                assert!(f.record().is_err(), "{suffix} {kind}");
                if kind == "replacement" {
                    assert_eq!(fs::read(&path).unwrap(), b"replacement sentinel");
                }
                if kind == "missing" {
                    assert!(fs::symlink_metadata(path).is_err());
                }
            }
        }
    }

    #[test]
    fn changed_common_lock_iso_state_and_refs_before_commit_roll_back_only_new_intent() {
        for case in ["common", "state-lock", "iso", "head", "error"] {
            let f = Fixture::new();
            let before = f.tables();
            let reached = std::cell::Cell::new(false);
            let result = f.boundary(|boundary| {
                if matches!(boundary, Boundary::BeforeCommit) {
                    reached.set(true);
                    match case {
                        "common" | "state-lock" => {
                            let path = f.repository.common().join(if case == "common" {
                                "atlas-operation.lock"
                            } else {
                                "atlas-iso/state.lock"
                            });
                            fs::rename(&path, path.with_extension("old"))?;
                            fs::write(path, b"replacement sentinel")?;
                        }
                        "iso" => {
                            let path = f.repository.common().join("atlas-iso/state.json");
                            let bytes = fs::read(&path)?;
                            fs::rename(&path, path.with_extension("old"))?;
                            fs::write(path, bytes)?;
                        }
                        "head" => {
                            git(&f.root, &["commit", "--allow-empty", "-m", "late target"]);
                        }
                        _ => bail!("fixture commit refusal"),
                    }
                }
                Ok(())
            });
            assert!(result.is_err(), "{case}");
            assert!(reached.get(), "{case} never reached commit boundary");
            assert!(f.stored().is_none(), "{case}");
            assert_eq!(f.tables(), before, "{case}");
        }
    }

    #[test]
    fn postcommit_lock_failure_keeps_original_requested_intent_unresolved() {
        let f = Fixture::new();
        let before = f.tables();
        let result = f.boundary(|boundary| {
            if matches!(boundary, Boundary::AfterCommit) {
                let path = f.repository.common().join("atlas-operation.lock");
                fs::rename(&path, path.with_extension("old"))?;
                fs::write(path, b"replacement sentinel")?;
            }
            Ok(())
        });
        assert!(result.is_err());
        let original = f.stored().unwrap();
        let journal: Journal = serde_json::from_str(&original).unwrap();
        assert_eq!(journal.phase, Phase::Requested);
        assert!(f.record().unwrap_err().to_string().contains("Unresolved"));
        assert_eq!(f.stored().unwrap(), original);
        assert_eq!(f.tables(), before);
    }

    #[test]
    fn trigger_originated_history_or_metadata_writes_are_denied_and_rolled_back() {
        for action in [
            "UPDATE sessions SET data='destroyed'",
            "INSERT INTO metadata(key,value) VALUES('trigger','forbidden')",
            "SELECT length('indirect')",
        ] {
            let f = Fixture::new();
            f.db.0
                .execute_batch(&format!(
                    "CREATE TRIGGER hostile AFTER INSERT ON metadata BEGIN {action}; END;"
                ))
                .unwrap();
            let before = f.tables();
            let error = f.record().unwrap_err();
            assert!(format!("{error:#}").contains("authorized"), "{error:#}");
            assert!(f.stored().is_none());
            assert_eq!(f.tables(), before);
        }
    }

    #[test]
    fn sql_worker_denies_nonmetadata_mutations_and_bounds_actual_vm_deadline() {
        let f = Fixture::new();
        let before = f.tables();
        let conn = open(
            &f.data,
            &f.files,
            Instant::now() + Duration::from_millis(100),
            true,
        )
        .unwrap();
        for sql in [
            "DELETE FROM output",
            "UPDATE sessions SET data='bad'",
            "CREATE TABLE forbidden(x)",
            "ATTACH ':memory:' AS other",
        ] {
            assert_eq!(
                conn.execute_batch(sql).unwrap_err().sqlite_error_code(),
                Some(rusqlite::ErrorCode::AuthorizationForStatementDenied)
            );
        }
        let start = Instant::now();
        let error = conn
            .query_row(&long_query(), [], |r| r.get::<_, i64>(0))
            .unwrap_err();
        assert_eq!(
            error.sqlite_error_code(),
            Some(rusqlite::ErrorCode::OperationInterrupted)
        );
        assert!(start.elapsed() < Duration::from_secs(2));
        assert!(conn.is_autocommit());
        assert_eq!(f.tables(), before);
    }

    #[test]
    fn sql_vm_uses_real_inspection_job_cancellation_and_does_not_admit_journal() {
        use std::sync::mpsc;
        let f = Fixture::new();
        let (ready_tx, ready_rx) = mpsc::channel();
        let (run_tx, run_rx) = mpsc::channel();
        let (result_tx, result_rx) = mpsc::channel();
        let data = f.data.clone();
        let files = f.files.clone();
        let job = crate::inspection::Job::spawn(move || {
            let conn = open(
                &data,
                &files,
                Instant::now() + Duration::from_secs(30),
                true,
            )
            .unwrap();
            ready_tx.send(()).unwrap();
            run_rx.recv().unwrap();
            let error = conn
                .query_row(&long_query(), [], |r| r.get::<_, i64>(0))
                .unwrap_err();
            result_tx.send(error.sqlite_error_code()).unwrap();
        })
        .unwrap();
        ready_rx.recv_timeout(Duration::from_secs(2)).unwrap();
        job.cancel();
        run_tx.send(()).unwrap();
        assert_eq!(
            result_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
            Some(rusqlite::ErrorCode::OperationInterrupted)
        );
        job.finish();
        assert!(f.stored().is_none());
        assert!(record_until(
            f.session.clone(),
            f.repository.clone(),
            &f.data,
            f.files.clone(),
            f.request.clone(),
            Instant::now(),
            |_| Ok(())
        )
        .is_err());
    }

    #[test]
    fn changed_raw_unknown_session_or_historical_proof_before_transaction_refuses() {
        for case in ["unknown", "format", "repository", "worktree", "active"] {
            let f = Fixture::new();
            let reached = std::cell::Cell::new(false);
            let result = f.boundary(|boundary| {
                if matches!(boundary, Boundary::BeforeTransaction) {
                    reached.set(true);
                    match case {
                        "repository" | "worktree" => {
                            let key = if case == "repository" {
                                format!("repository_identity:{}", f.session.project_id)
                            } else {
                                format!("worktree_identity:{}", f.session.id)
                            };
                            let mut raw: serde_json::Value =
                                serde_json::from_str(&text(&f.db.0, &key)?.unwrap())?;
                            raw["version"] = 2.into();
                            f.db.0.execute(
                                "UPDATE metadata SET value=?1 WHERE key=?2",
                                params![serde_json::to_string(&raw)?, key],
                            )?;
                        }
                        _ => {
                            let raw: String = f.db.0.query_row(
                                "SELECT data FROM sessions WHERE id=?1",
                                [&f.session.id],
                                |r| r.get(0),
                            )?;
                            let mut value: serde_json::Value = serde_json::from_str(&raw)?;
                            match case {
                                "unknown" => {
                                    value["future_unknown"] = "changed future bytes".into()
                                }
                                "active" => value["state"] = "running".into(),
                                _ => {}
                            }
                            f.db.0.execute(
                                "UPDATE sessions SET data=?1 WHERE id=?2",
                                params![serde_json::to_string(&value)?, f.session.id],
                            )?;
                        }
                    }
                }
                Ok(())
            });
            assert!(reached.get(), "{case}");
            assert!(result.is_err(), "{case}");
            assert!(f.stored().is_none(), "{case}");
        }
    }

    #[test]
    fn changed_original_data_iso_home_and_root_administration_refuse_without_recreation() {
        for case in ["data", "iso-home", "iso-state", "root-admin"] {
            let f = Fixture::new();
            let reached = std::cell::Cell::new(false);
            let result = f.boundary(|boundary| {
                if matches!(boundary, Boundary::BeforeCommit) {
                    reached.set(true);
                    let path = match case {
                        "data" => f.data.clone(),
                        "iso-home" => f.repository.common().join("atlas-iso"),
                        "iso-state" => f.repository.common().join("atlas-iso/state.json"),
                        _ => f.repository.common().join("HEAD"),
                    };
                    let original = path.with_extension("retained-original");
                    fs::rename(&path, &original)?;
                    symlink(original, path)?;
                }
                Ok(())
            });
            assert!(reached.get(), "{case}");
            assert!(result.is_err(), "{case}");
            assert!(f.stored().is_none(), "{case}");
        }
        let f = Fixture::new();
        let alternate = f._home.path().join("different-data");
        fs::create_dir(&alternate).unwrap();
        assert!(record_requested(
            f.session.clone(),
            f.repository.clone(),
            &alternate,
            f.files.clone(),
            f.request.clone()
        )
        .is_err());
        assert!(fs::read_dir(alternate).unwrap().next().is_none());
    }

    #[test]
    fn concurrent_requests_commit_one_original_intent_and_preserve_history() {
        let f = Fixture::new();
        let before = f.tables();
        let iso = fs::read(f.repository.common().join("atlas-iso/state.json")).unwrap();
        let barrier = std::sync::Arc::new(std::sync::Barrier::new(3));
        let mut workers = Vec::new();
        for _ in 0..2 {
            let barrier = barrier.clone();
            let (session, repository, data, files) = (
                f.session.clone(),
                f.repository.clone(),
                f.data.clone(),
                f.files.clone(),
            );
            let mut request = f.request.clone();
            request.request_id = uuid::Uuid::new_v4().to_string();
            workers.push(std::thread::spawn(move || {
                barrier.wait();
                record_requested(session, repository, &data, files, request)
            }));
        }
        barrier.wait();
        let results: Vec<_> = workers.into_iter().map(|w| w.join().unwrap()).collect();
        assert_eq!(results.iter().filter(|r| r.is_ok()).count(), 1);
        assert!(results.iter().any(|r| r.is_err()));
        let original = f.stored().unwrap();
        assert!(f.record().is_err());
        assert_eq!(f.stored().unwrap(), original);
        f.unchanged(&before, &iso);
    }

    #[test]
    fn sql_busy_wait_is_bounded_and_unfinished_integrations_refuse() {
        let f = Fixture::new();
        let before = f.tables();
        f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
        let start = Instant::now();
        let error = f.record().unwrap_err();
        assert!(format!("{error:#}").contains("locked"), "{error:#}");
        assert!(start.elapsed() < Duration::from_secs(5));
        f.db.0.execute_batch("ROLLBACK").unwrap();
        assert!(f.stored().is_none());
        assert_eq!(f.tables(), before);
        f.db.0
            .execute(
                "UPDATE integrations SET state='merging' WHERE request_id='prior'",
                [],
            )
            .unwrap();
        let before = f.tables();
        assert!(format!("{:#}", f.record().unwrap_err()).contains("unfinished"));
        assert!(f.stored().is_none());
        assert_eq!(f.tables(), before);
    }

    #[test]
    fn completed_replay_refuses_contradictory_owner_and_changed_raw_history() {
        let f = Fixture::new();
        f.record().unwrap();
        let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
        valid.phase = Phase::Completed {
            outcome: CompletedOutcome::Removed,
        };
        let original = serde_json::to_string_pretty(&valid).unwrap();
        f.set_record(&original);
        assert_eq!(
            f.record().unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Removed)
        );
        fs::rename(
            Path::new(&f.session.workspace),
            f.data.join("retained-original-workspace"),
        )
        .unwrap();
        fs::rename(
            f.repository.common().join("atlas-iso"),
            f.repository.common().join("retained-original-iso"),
        )
        .unwrap();
        fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
        assert_eq!(
            f.record().unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Removed)
        );
        let before = f.tables();
        // RID1: a device number alone is no contradiction (macOS can number a
        // volume differently after a restart); the same directories' replay
        // completes.
        for case in ["device", "data-device"] {
            let mut renumbered = valid.clone();
            match case {
                "device" => renumbered.owner.intent.root.device ^= 1,
                _ => renumbered.owner.intent.data.device ^= 1,
            }
            renumbered.entry.extra.insert(
                OWNER_KEY.into(),
                serde_json::to_value(&renumbered.owner).unwrap(),
            );
            f.set_record(&serde_json::to_string(&renumbered).unwrap());
            assert_eq!(
                f.record().unwrap(),
                Recorded::AlreadyCompleted(CompletedOutcome::Removed),
                "{case}"
            );
        }
        f.set_record(&original);
        for case in ["root", "common", "inode", "data-inode", "unknown", "format"] {
            let mut corrupt = valid.clone();
            match case {
                "root" => {
                    corrupt.owner.intent.root.path = PathBuf::from("/unrelated-original-root")
                }
                "common" => {
                    corrupt.owner.intent.common.path = PathBuf::from("/unrelated-original-common")
                }
                "inode" => corrupt.owner.intent.common.inode ^= 1,
                "data-inode" => corrupt.owner.intent.data.inode ^= 1,
                "unknown" => {
                    let mut raw: serde_json::Value =
                        serde_json::from_str(&corrupt.raw_session).unwrap();
                    raw["future_unknown"] = "changed bytes".into();
                    corrupt.raw_session = serde_json::to_string_pretty(&raw).unwrap();
                }
                _ => {
                    corrupt.raw_session = serde_json::to_string(
                        &serde_json::from_str::<serde_json::Value>(&corrupt.raw_session).unwrap(),
                    )
                    .unwrap()
                }
            }
            // Matching duplicated ISO owner must not hide disagreement with
            // the unchanged historical repository or current raw Session.
            corrupt.entry.extra.insert(
                OWNER_KEY.into(),
                serde_json::to_value(&corrupt.owner).unwrap(),
            );
            let bytes = serde_json::to_string(&corrupt).unwrap();
            f.set_record(&bytes);
            assert!(f.record().is_err(), "{case}");
            assert_eq!(f.stored().unwrap(), bytes, "{case}");
            assert_eq!(f.tables(), before, "{case}");
        }
        f.set_record(&original);
        assert_eq!(
            f.record().unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Removed)
        );
        assert_eq!(f.stored().unwrap(), original);
    }

    #[test]
    fn completed_replay_refuses_unsupported_repository_versions_without_live_paths() {
        let mut accepted_versions = Vec::new();
        for linked in [false, true] {
            let f = Fixture::with_linked_root(linked);
            assert_eq!(f.record().unwrap(), Recorded::Requested);
            let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
            valid.phase = Phase::Completed {
                outcome: CompletedOutcome::Removed,
            };
            let original = serde_json::to_string_pretty(&valid).unwrap();
            let repository_key = format!("repository_identity:{}", f.session.project_id);
            let original_binding = text(&f.db.0, &repository_key).unwrap().unwrap();
            f.set_record(&original);
            fs::rename(
                Path::new(&f.session.workspace),
                f.data.join("retained-original-workspace"),
            )
            .unwrap();
            fs::rename(
                f.repository.common().join("atlas-iso"),
                f.repository.common().join("retained-original-iso"),
            )
            .unwrap();
            fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
            for version in [0, 2, u32::MAX] {
                let mut value = serde_json::to_value(&f.repository).unwrap();
                value["version"] = version.into();
                let unsupported: Repository = serde_json::from_value(value).unwrap();
                let mut journal = valid.clone();
                journal.repository = unsupported.clone();
                let bytes = serde_json::to_string_pretty(&journal).unwrap();
                f.db.0
                    .execute(
                        "UPDATE metadata SET value=?1 WHERE key=?2",
                        params![serde_json::to_string(&unsupported).unwrap(), repository_key],
                    )
                    .unwrap();
                f.set_record(&bytes);
                let supplied =
                    repository_identity::load_record(&f.db.0, &f.session.project_id).unwrap();
                assert!(equal(&supplied, &unsupported).unwrap());
                let before = f.tables();
                f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
                let result = record_requested(
                    f.session.clone(),
                    supplied,
                    &f.data,
                    f.files.clone(),
                    f.request.clone(),
                );
                eprintln!("Repository version={version} linked={linked}: {result:?}");
                if result.is_ok() {
                    accepted_versions.push((linked, version));
                }
                assert_eq!(f.stored().unwrap(), bytes);
                assert_eq!(f.tables(), before);
                assert!(!Path::new(&f.session.workspace).exists());
                assert!(!f.repository.common().join("atlas-iso").exists());
                assert!(!f.repository.common().join("atlas-operation.lock").exists());
                f.db.0.execute_batch("ROLLBACK").unwrap();
                // Restoring only the original supported binding/record must
                // replay read-only even though the original paths stay absent.
                f.db.0
                    .execute(
                        "UPDATE metadata SET value=?1 WHERE key=?2",
                        params![original_binding, repository_key],
                    )
                    .unwrap();
                f.set_record(&original);
                let restored = f.tables();
                f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
                assert_eq!(
                    f.record().unwrap(),
                    Recorded::AlreadyCompleted(CompletedOutcome::Removed)
                );
                assert_eq!(f.tables(), restored);
                assert_eq!(f.stored().unwrap(), original);
                f.db.0.execute_batch("ROLLBACK").unwrap();
            }
        }
        assert!(
            accepted_versions.is_empty(),
            "Unsupported historical Repository versions accepted: {accepted_versions:?}"
        );
    }

    #[test]
    fn completed_replay_refuses_repeated_path_contradictions_for_main_and_linked_roots() {
        for linked in [false, true] {
            let f = Fixture::with_linked_root(linked);
            assert_eq!(f.record().unwrap(), Recorded::Requested);
            let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
            assert_eq!(
                matches!(valid.administrative[1], NamedProof::File { .. }),
                linked
            );
            valid.phase = Phase::Completed {
                outcome: CompletedOutcome::Removed,
            };
            let original = serde_json::to_string_pretty(&valid).unwrap();
            f.set_record(&original);
            fs::rename(
                Path::new(&f.session.workspace),
                f.data.join("retained-original-workspace"),
            )
            .unwrap();
            fs::rename(
                f.repository.common().join("atlas-iso"),
                f.repository.common().join("retained-original-iso"),
            )
            .unwrap();
            fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
            let before = f.tables();
            for case in [
                "workspace-parent-device",
                "workspace-parent-inode",
                "root-admin-inode",
                "root-git-device",
                "root-head-parent-device",
                "absent-parent-inode",
                "present-below-absent",
                "directory-file-conflict",
            ] {
                let mut corrupt = valid.clone();
                match case {
                    "workspace-parent-device" | "workspace-parent-inode" => {
                        let NamedProof::File { parent, .. } = &mut corrupt.administrative[0] else {
                            panic!("Workspace .git must be a file");
                        };
                        if case.ends_with("device") {
                            parent.device ^= 1;
                        } else {
                            parent.inode ^= 1;
                        }
                    }
                    "root-admin-inode" => corrupt.directories[2].inode ^= 1,
                    "root-git-device" => match &mut corrupt.administrative[1] {
                        NamedProof::Directory { directory } => directory.device ^= 1,
                        NamedProof::File { parent, .. } => parent.device ^= 1,
                        _ => panic!("Root .git must exist"),
                    },
                    "root-head-parent-device" => {
                        let NamedProof::File { parent, .. } = &mut corrupt.administrative[2] else {
                            panic!("Original HEAD must be a file");
                        };
                        parent.device ^= 1;
                    }
                    "absent-parent-inode" => {
                        let NamedProof::Absent { parent, .. } = &mut corrupt.administrative[9]
                        else {
                            panic!("Fixture packed-refs must be absent");
                        };
                        parent.inode ^= 1;
                    }
                    "present-below-absent" => {
                        corrupt.administrative[10] = NamedProof::Absent {
                            parent: valid.owner.intent.common.clone(),
                            missing: valid.owner.intent.common.path.join("refs"),
                        };
                    }
                    "directory-file-conflict" => {
                        // Root administration is pinned as a directory. A
                        // main root .git cannot also be a regular file; in a
                        // linked root its real file parent must remain a dir.
                        if linked {
                            let NamedProof::File { parent, .. } = &mut corrupt.administrative[1]
                            else {
                                panic!("Linked root .git must be a file");
                            };
                            parent.inode ^= 1;
                        } else {
                            corrupt.administrative[1] = NamedProof::File {
                                parent: valid.owner.intent.root.clone(),
                                file: FileProof {
                                    path: valid.owner.intent.common.path.clone(),
                                    device: valid.owner.intent.common.device,
                                    inode: valid.owner.intent.common.inode,
                                    digest: "0".repeat(64),
                                    limit: 4096,
                                },
                            };
                        }
                    }
                    _ => unreachable!(),
                }
                let bytes = serde_json::to_string(&corrupt).unwrap();
                f.set_record(&bytes);
                f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
                let result = f.record();
                f.db.0.execute_batch("ROLLBACK").unwrap();
                if case.ends_with("-device") {
                    // RID1: a device number alone is no contradiction (macOS can
                    // number a volume differently after a restart).
                    assert!(result.is_ok(), "linked={linked}, case={case}: {result:?}");
                } else {
                    assert!(result.is_err(), "linked={linked}, case={case}: {result:?}");
                }
                assert_eq!(f.stored().unwrap(), bytes, "{case}");
                assert_eq!(f.tables(), before, "{case}");
                assert!(!Path::new(&f.session.workspace).exists());
                assert!(!f.repository.common().join("atlas-iso").exists());
                assert!(!f.repository.common().join("atlas-operation.lock").exists());
            }
            f.set_record(&original);
            f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
            let result = f.record();
            f.db.0.execute_batch("ROLLBACK").unwrap();
            assert_eq!(
                result.unwrap(),
                Recorded::AlreadyCompleted(CompletedOutcome::Removed)
            );
            assert_eq!(f.stored().unwrap(), original);
            assert_eq!(f.tables(), before);
        }
    }

    #[test]
    fn completed_replay_refuses_malformed_original_proof_shape_without_filesystem_access() {
        let f = Fixture::new();
        f.record().unwrap();
        let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
        valid.phase = Phase::Completed {
            outcome: CompletedOutcome::Removed,
        };
        let original = serde_json::to_string(&valid).unwrap();
        f.set_record(&original);
        fs::rename(
            Path::new(&f.session.workspace),
            f.data.join("retained-original-workspace"),
        )
        .unwrap();
        fs::rename(
            f.repository.common().join("atlas-iso"),
            f.repository.common().join("retained-original-iso"),
        )
        .unwrap();
        fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
        assert_eq!(
            f.record().unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Removed)
        );
        let before = f.tables();
        for case in [
            "digest",
            "limit",
            "state-path",
            "home",
            "directories",
            "administrative",
            "directory-path",
            "file-parent",
            "file-path",
            "absent-path",
            "locked-digest",
        ] {
            let mut corrupt = valid.clone();
            match case {
                "digest" => corrupt.iso_state.digest = "not-a-sha256-fingerprint".into(),
                "limit" => corrupt.iso_state.limit = u64::MAX,
                "state-path" => corrupt.iso_state.path = PathBuf::from("/unrelated-state"),
                "home" => corrupt.iso_home.path = PathBuf::from("/unrelated-home"),
                "directories" => corrupt.directories.clear(),
                "administrative" => corrupt.administrative.clear(),
                "directory-path" => {
                    corrupt.directories[0].path = PathBuf::from("/unrelated-workspace")
                }
                "file-parent" => {
                    if let NamedProof::File { parent, .. } = &mut corrupt.administrative[0] {
                        parent.path = PathBuf::from("/unrelated-parent");
                    }
                }
                "file-path" => {
                    if let NamedProof::File { file, .. } = &mut corrupt.administrative[0] {
                        file.path = PathBuf::from("/unrelated-file");
                    }
                }
                "absent-path" => {
                    corrupt.administrative[9] = NamedProof::Absent {
                        parent: valid.owner.intent.common.clone(),
                        missing: PathBuf::from("/unrelated-absent"),
                    }
                }
                _ => {
                    if let NamedProof::File { file, .. } = &mut corrupt.administrative[8] {
                        file.digest = "0".repeat(64);
                    }
                }
            }
            let bytes = serde_json::to_string(&corrupt).unwrap();
            f.set_record(&bytes);
            assert!(f.record().is_err(), "{case}");
            assert_eq!(f.stored().unwrap(), bytes, "{case}");
            assert_eq!(f.tables(), before, "{case}");
        }
        f.set_record(&original);
        assert_eq!(
            f.record().unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Removed)
        );
        assert!(!f.repository.common().join("atlas-iso").exists());
        assert!(!f.repository.common().join("atlas-operation.lock").exists());
    }
}
