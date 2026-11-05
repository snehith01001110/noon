//! Explicit adoption of a stopped, materialized, ownerless legacy workspace.
//! Freeze current proof and original baseline before adding only its ISO owner.
//! No startup replay, owner replacement, lifecycle change, launch or cleanup.
use crate::{
    database::Session,
    inspection::check_cancelled,
    repository_identity::{self, Repository, Worktree},
    review::GitReader,
    workspace_lifecycle,
    workspace_reconciliation::{equal, lock_error, session, text, DatabaseFiles},
};
use anyhow::{bail, Context, Result};
use iso_code::{
    restricted::{DirectoryIdentity, OwnerIntent, OwnerRecord, OWNER_KEY},
    state::ActiveWorktreeEntry,
    types::WorktreeState,
};
use rusqlite::{params, Connection, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    path::Path,
    time::{Duration, Instant},
};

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

fn filesystem(journal: &Journal) -> Result<()> {
    check_cancelled()?;
    journal.repository.validate_directories()?;
    journal.owner.validate_metadata()?;
    journal.owner.intent.validate()?;
    DirectoryIdentity::capture(&journal.owner.intent.path)?;
    journal.worktree.validate_directories()
}

fn exclude_reconciliation(conn: &Connection, expected: &Session) -> Result<()> {
    if text(conn, &format!("workspace_reconciliation:{}", expected.id))?.is_some() {
        bail!("Already-owned reconciliation intent exists; legacy adoption cannot replace ownership evidence");
    }
    Ok(())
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
        bail!("Frozen legacy workspace proof contradicts proposed owner; retained");
    }
    let git = GitReader::until(&journal.owner.intent.path, deadline)?;
    DirectoryIdentity::capture(Path::new(&git.text(&["rev-parse", "--absolute-git-dir"])?))?;
    if git.text(&["cat-file", "-t", &journal.owner.base_commit])? != "commit" {
        bail!("Original legacy baseline is not a commit; moving HEAD is never a baseline");
    }
    if !equal(
        &iso_code::restricted::retained_entry(&journal.owner.intent)?
            .context("Legacy adoption entry disappeared; retained")?,
        observed,
    )? {
        bail!("Legacy ISO evidence changed during validation; retained");
    }
    filesystem(journal)
}

fn authorized(
    conn: &Connection,
    expected: &Session,
    journal: &Journal,
    files: &DatabaseFiles,
) -> Result<()> {
    files.validate_connection(conn)?;
    exclude_reconciliation(conn, expected)?;
    let (current, _) = session(conn, expected)?;
    if current.base_commit.as_ref() != Some(&journal.owner.base_commit)
        || !equal(
            &repository_identity::load_record(conn, &expected.project_id)?,
            &journal.repository,
        )?
        || !equal(
            &workspace_lifecycle::binding(conn, &expected.id)?
                .context("Frozen legacy workspace proof disappeared; retained")?,
            &journal.worktree,
        )?
    {
        bail!("Durable adoption baseline or historical proof changed; retained");
    }
    let stored: Journal = serde_json::from_str(
        &text(conn, &format!("workspace_adoption:{}", expected.id))?
            .context("Adoption intent disappeared; retained")?,
    )
    .context("Invalid adoption intent; retained")?;
    if !equal(&stored, journal)? {
        bail!("Adoption intent changed; retained");
    }
    filesystem(journal)?;
    exclude_reconciliation(conn, expected)?;
    files.validate_connection(conn)
}

pub fn adopt(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
) -> Result<Value> {
    let deadline = Instant::now() + Duration::from_secs(30);
    check_cancelled()?;
    files.validate_files()?;
    // Never run Database::open startup lifecycle recovery in this worker.
    let mut conn = Connection::open_with_flags(
        data.join("atlas.sqlite3"),
        rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )?;
    files.validate_connection(&conn)?;
    DatabaseFiles::preserve_sidecars(&conn)?;
    conn.busy_timeout(Duration::from_secs(5))?;
    conn.pragma_update(None, "synchronous", "FULL")?;
    let (current, _) = session(&conn, &expected)?;
    let key = format!("workspace_adoption:{}", expected.id);
    let previous = text(&conn, &key)?;
    exclude_reconciliation(&conn, &expected)?;
    repository.validate_until(deadline)?;
    let intent = OwnerIntent::capture(
        &expected.id,
        &expected.project_id,
        data,
        repository.root(),
        repository.common(),
    )?;
    if intent.path != Path::new(&current.workspace) || intent.branch != current.branch {
        bail!("Legacy session is outside its exact private workspace; retained");
    }
    let observed = iso_code::restricted::retained_entry(&intent)?
        .context("Legacy ISO entry is missing; no state was initialized")?;
    if observed.state != WorktreeState::Locked
        || observed.path != current.workspace
        || observed.branch != current.branch
        || current
            .base_commit
            .as_ref()
            .is_some_and(|base| *base != observed.base_commit)
    {
        bail!("Legacy session baseline, branch, path or Locked lifecycle disagree; retained");
    }
    let mut journal = if let Some(previous) = &previous {
        let journal: Journal =
            serde_json::from_str(previous).context("Invalid adoption intent; bytes retained")?;
        if journal.version != 1
            || !matches!(journal.state.as_str(), "prepared" | "completed")
            || journal.session_id != expected.id
            || journal.project_id != expected.project_id
            || !equal(&journal.repository, &repository)?
            // RID1: the same directories by path and inode.
            || !journal.owner.intent.same_owner(&intent)
            || journal.entry.state != WorktreeState::Locked
            || journal.entry.extra.contains_key(OWNER_KEY)
            || journal.entry.path != current.workspace
            || journal.entry.branch != current.branch
            || journal.entry.base_commit != journal.owner.base_commit
        {
            bail!("Unsupported or conflicting legacy adoption intent; retained");
        }
        authorized(&conn, &expected, &journal, &files)?;
        journal
    } else {
        if observed.extra.contains_key(OWNER_KEY) {
            bail!("Existing owner cannot be adopted or replaced; use already-owned reconciliation");
        }
        DirectoryIdentity::capture(Path::new(&current.workspace))
            .context("Legacy materialization is incomplete or unsafe; retained")?;
        let worktree = match workspace_lifecycle::binding(&conn, &expected.id)? {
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
            owner: OwnerRecord {
                intent,
                base_commit: observed.base_commit.clone(),
            },
            worktree,
            entry: observed.clone(),
            state: "prepared".into(),
        }
    };
    let mut adopted = journal.entry.clone();
    adopted
        .extra
        .insert(OWNER_KEY.into(), serde_json::to_value(&journal.owner)?);
    if !equal(&observed, &journal.entry)? && !equal(&observed, &adopted)? {
        bail!("Legacy ISO entry contradicts frozen adoption intent; retained");
    }
    evidence(&journal, &observed, deadline)?;
    if journal.state == "completed" {
        if !equal(&observed, &adopted)? {
            bail!("Completed adoption ownership changed; retained");
        }
        authorized(&conn, &expected, &journal, &files)?;
        return Ok(
            json!({"version":1,"session_id":expected.id,"kind":"adopted","mutation_performed":false,"base_commit":journal.owner.base_commit}),
        );
    }
    let _lock = iso_code::lock::StateLock::acquire_existing_checked(
        &journal.repository.common().join("atlas-operation.lock"),
        5000,
        || {
            (|| {
                if Instant::now() >= deadline {
                    bail!("Adoption deadline exhausted; retained");
                }
                files.validate_connection(&conn)?;
                exclude_reconciliation(&conn, &expected)?;
                filesystem(&journal)?;
                if previous.is_some() {
                    authorized(&conn, &expected, &journal, &files)?;
                }
                Ok(())
            })()
            .map_err(lock_error)
        },
    )?;
    evidence(&journal, &observed, deadline)?;
    files.validate_connection(&conn)?;
    if previous.is_none() {
        let bytes = serde_json::to_string(&journal)?;
        if bytes.len() > 64 * 1024 {
            bail!("Adoption intent exceeds its limit; retained");
        }
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        files.validate_connection(&tx)?;
        exclude_reconciliation(&tx, &expected)?;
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
            bail!("Original adoption baseline or project binding changed before persistence; retained");
        }
        match workspace_lifecycle::binding(&tx, &expected.id)? {
            Some(proof) if !equal(&proof, &journal.worktree)? => {
                bail!("Historical legacy workspace proof changed; retained");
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
        exclude_reconciliation(&tx, &expected)?;
        files.validate_connection(&tx)?;
        tx.commit()?;
    } else {
        authorized(&conn, &expected, &journal, &files)?;
    }
    if equal(&observed, &journal.entry)? {
        iso_code::restricted::adopt_legacy_owner(&journal.owner, &journal.entry, || {
            (|| {
                authorized(&conn, &expected, &journal, &files)?;
                evidence(&journal, &journal.entry, deadline)?;
                authorized(&conn, &expected, &journal, &files)
            })().map_err(lock_error)
        }).context("Adoption proof/intent retained; ISO owner write incomplete, retry this explicit action after inspection")?;
    }
    evidence(&journal, &adopted, deadline)?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    authorized(&tx, &expected, &journal, &files)?;
    journal.state = "completed".into();
    tx.execute(
        "UPDATE metadata SET value=?1 WHERE key=?2",
        params![serde_json::to_string(&journal)?, key],
    )?;
    filesystem(&journal)?;
    files.validate_connection(&tx)?;
    tx.commit()?;
    Ok(
        json!({"version":1,"session_id":expected.id,"kind":"adopted","mutation_performed":true,"base_commit":journal.owner.base_commit}),
    )
}
