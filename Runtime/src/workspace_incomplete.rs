//! Explicit durable diagnostic for incomplete owned Creating intent. No ISO,
//! baseline, workspace proof, lifecycle or file changes; never cleanup authority.
use crate::{
    database::Session,
    inspection::check_cancelled,
    repository_identity::{self, Repository},
    review::GitReader,
    workspace_lifecycle,
    workspace_reconciliation::{equal, lock_error, session, text, DatabaseFiles},
};
use anyhow::{bail, Context, Result};
use iso_code::{
    restricted::{DirectoryIdentity, OwnerRecord, OWNER_KEY},
    state::ActiveWorktreeEntry,
    types::WorktreeState,
};
use rusqlite::{params, Connection, Transaction, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    fs,
    path::Path,
    time::{Duration, Instant},
};

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Observation {
    // Current diagnostic identities, never historical worktree ownership.
    directory: Option<DirectoryIdentity>,
    registration: Option<Vec<String>>,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Annotation {
    version: u32,
    session_id: String,
    project_id: String,
    session: Value,
    repository: Repository,
    owner: OwnerRecord,
    entry: ActiveWorktreeEntry,
    iso_home: DirectoryIdentity,
    workspaces: DirectoryIdentity,
    observation: Observation,
    state: String,
}

fn owner_matches(
    current: &Session,
    repository: &Repository,
    data: &Path,
    entry: &ActiveWorktreeEntry,
    owner: &OwnerRecord,
) -> Result<()> {
    owner.validate_metadata()?;
    if entry.state != WorktreeState::Creating
        || entry.path != current.workspace
        || entry.branch != current.branch
        || owner.intent.session_id != current.id
        || owner.intent.project_id != current.project_id
        || owner.intent.data.path != data
        || owner.intent.root.path != repository.root()
        || owner.intent.common.path != repository.common()
        || owner.intent.path != Path::new(&current.workspace)
        || owner.intent.branch != current.branch
        || owner.base_commit != entry.base_commit
        || entry.extra.get(OWNER_KEY) != Some(&serde_json::to_value(owner)?)
        || current
            .base_commit
            .as_ref()
            .is_some_and(|base| *base != owner.base_commit)
    {
        bail!(
            "Session, owner, original creation baseline or Creating lifecycle disagree; retained"
        );
    }
    owner.intent.validate()?;
    Ok(())
}

fn conflicts(conn: &Connection, expected: &Session) -> Result<()> {
    if workspace_lifecycle::binding(conn, &expected.id)?.is_some() {
        bail!("Historical worktree proof exists; missing retained work is not incomplete creation authority");
    }
    for prefix in ["workspace_reconciliation", "workspace_adoption"] {
        if text(conn, &format!("{prefix}:{}", expected.id))?.is_some() {
            bail!("Another recovery intent exists; incomplete annotation cannot replace it");
        }
    }
    Ok(())
}

fn filesystem(annotation: &Annotation) -> Result<()> {
    check_cancelled()?;
    annotation.repository.validate_directories()?;
    annotation.owner.validate_metadata()?;
    annotation.owner.intent.validate()?;
    annotation.iso_home.validate()?;
    annotation.workspaces.validate()?;
    match &annotation.observation.directory {
        Some(directory) => directory.validate()?,
        None => match fs::symlink_metadata(&annotation.owner.intent.path) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
            Ok(_) => {
                bail!("Previously absent creation target appeared; partial artifacts retained")
            }
        },
    }
    Ok(())
}

fn observe(owner: &OwnerRecord, repository: &Repository, deadline: Instant) -> Result<Observation> {
    owner.intent.validate()?;
    repository.validate_until(deadline)?;
    let directory = match fs::symlink_metadata(&owner.intent.path) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
        Err(error) => return Err(error.into()),
        Ok(_) => Some(DirectoryIdentity::capture(&owner.intent.path)?),
    };
    let git = GitReader::until(repository.root(), deadline)?;
    if git.text(&["cat-file", "-t", &owner.base_commit])? != "commit" {
        bail!("Original creation baseline is not a commit; no moving HEAD was used");
    }
    let bytes = git.bytes(&["worktree", "list", "--porcelain", "-z"])?;
    let fields: Vec<_> = bytes.split(|byte| *byte == 0).collect();
    let path = format!("worktree {}", owner.intent.path.display());
    let branch = format!("branch refs/heads/{}", owner.intent.branch);
    let related: Vec<_> = fields
        .split(|field| field.is_empty())
        .filter(|record| record.contains(&path.as_bytes()) || record.contains(&branch.as_bytes()))
        .collect();
    if related.len() > 1
        || related.iter().any(|record| {
            !record.contains(&path.as_bytes()) || !record.contains(&branch.as_bytes())
        })
    {
        bail!("Contradictory or ambiguous Git registration; incomplete annotation refused");
    }
    let registration = related
        .first()
        .map(|record| {
            if !record
                .iter()
                .any(|field| *field == b"locked" || field.starts_with(b"locked "))
            {
                bail!("Git registration is not Locked; no incomplete annotation authority");
            }
            record
                .iter()
                .map(|field| Ok(std::str::from_utf8(field)?.to_owned()))
                .collect::<Result<Vec<_>>>()
        })
        .transpose()?;
    if directory.is_some() && registration.is_some() {
        bail!("Creation has a checkout and exact Git registration; inspect or reconcile instead");
    }
    owner.intent.validate()?;
    repository.validate_directories()?;
    Ok(Observation {
        directory,
        registration,
    })
}

fn evidence(annotation: &Annotation, deadline: Instant) -> Result<()> {
    filesystem(annotation)?;
    if !equal(
        &observe(&annotation.owner, &annotation.repository, deadline)?,
        &annotation.observation,
    )? {
        bail!("Incomplete creation observation changed; original annotation retained");
    }
    if !equal(
        &iso_code::restricted::retained_entry(&annotation.owner.intent)?
            .context("Creating metadata disappeared; no state initialized")?,
        &annotation.entry,
    )? {
        bail!("Original Creating metadata changed; retained");
    }
    filesystem(annotation)
}

fn database(
    conn: &Connection,
    expected: &Session,
    annotation: &Annotation,
    files: &DatabaseFiles,
    previous: &Option<String>,
) -> Result<()> {
    files.validate_connection(conn)?;
    conflicts(conn, expected)?;
    let (_, raw) = session(conn, expected)?;
    if raw != annotation.session
        || !equal(
            &repository_identity::load_record(conn, &expected.project_id)?,
            &annotation.repository,
        )?
    {
        bail!("Original Session or project proof changed; annotation refused");
    }
    let current = text(conn, &format!("workspace_incomplete:{}", expected.id))?;
    match (previous, current) {
        (None, None) => {}
        (Some(_), Some(bytes)) => {
            let current: Annotation =
                serde_json::from_str(&bytes).context("Invalid incomplete annotation; retained")?;
            if !equal(&current, annotation)? {
                bail!("Incomplete annotation changed; existing record retained");
            }
        }
        _ => bail!("Incomplete annotation appeared or disappeared; retained"),
    }
    filesystem(annotation)?;
    conflicts(conn, expected)?;
    files.validate_connection(conn)
}

pub fn record(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
) -> Result<Value> {
    let deadline = Instant::now() + Duration::from_secs(30);
    check_cancelled()?;
    files.validate_files()?;
    let conn = Connection::open_with_flags(
        data.join("atlas.sqlite3"),
        rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )?;
    files.validate_connection(&conn)?;
    DatabaseFiles::preserve_sidecars(&conn)?;
    conn.busy_timeout(Duration::from_secs(5))?;
    conn.pragma_update(None, "synchronous", "FULL")?;
    let (current, raw) = session(&conn, &expected)?;
    conflicts(&conn, &expected)?;
    repository.validate_until(deadline)?;
    let key = format!("workspace_incomplete:{}", expected.id);
    let previous = text(&conn, &key)?;
    let annotation = if let Some(bytes) = &previous {
        let annotation: Annotation = serde_json::from_str(bytes)
            .context("Invalid incomplete annotation; existing bytes retained")?;
        if annotation.version != 1
            || annotation.state != "recorded"
            || annotation.session_id != expected.id
            || annotation.project_id != expected.project_id
            || !equal(&annotation.repository, &repository)?
        {
            bail!("Unsupported or conflicting incomplete annotation; retained");
        }
        annotation
    } else {
        let intent = iso_code::restricted::OwnerIntent::capture(
            &current.id,
            &current.project_id,
            data,
            repository.root(),
            repository.common(),
        )?;
        if intent.path != Path::new(&current.workspace) || intent.branch != current.branch {
            bail!("Session is outside its exact private creation target; retained");
        }
        let entry = iso_code::restricted::retained_entry(&intent)?
            .context("Creating metadata missing; no state initialized")?;
        let owner: OwnerRecord = serde_json::from_value(
            entry
                .extra
                .get(OWNER_KEY)
                .context("Existing Creating owner required; no legacy adoption")?
                .clone(),
        )?;
        owner_matches(&current, &repository, data, &entry, &owner)?;
        let observation = observe(&owner, &repository, deadline)?;
        Annotation {
            version: 1,
            session_id: expected.id.clone(),
            project_id: expected.project_id.clone(),
            session: raw,
            repository,
            iso_home: DirectoryIdentity::capture(&intent.common.path.join("atlas-iso"))?,
            workspaces: DirectoryIdentity::capture(&data.join("workspaces"))?,
            owner,
            entry,
            observation,
            state: "recorded".into(),
        }
    };
    // Validate both newly observed and persisted annotations using the same
    // authority. Current diagnostic directory captures never replace ownership.
    let owner = &annotation.owner;
    owner_matches(
        &current,
        &annotation.repository,
        data,
        &annotation.entry,
        owner,
    )?;
    if annotation.iso_home.path != annotation.repository.common().join("atlas-iso")
        || annotation.workspaces.path != data.join("workspaces")
        || annotation
            .observation
            .directory
            .as_ref()
            .is_some_and(|dir| dir.path != owner.intent.path)
    {
        bail!("Session, owner, original creation baseline or incomplete annotation disagree; retained");
    }
    database(&conn, &expected, &annotation, &files, &previous)?;
    evidence(&annotation, deadline)?;
    let answer = |mutation| {
        json!({"version":1,"session_id":expected.id,"kind":"incomplete",
        "annotation_recorded":true,"mutation_performed":mutation,"cleanup_authorized":false,
        "reason":if annotation.observation.directory.is_none() {"checkout_missing"} else {"git_registration_missing"}})
    };
    if previous.is_some() {
        database(&conn, &expected, &annotation, &files, &previous)?;
        return Ok(answer(false));
    }
    let bytes = serde_json::to_string(&annotation)?;
    // It copies the session record.
    if bytes.len() > crate::database::EMBEDDED_RECORD_LIMIT {
        bail!("Incomplete annotation exceeds its limit; retained");
    }
    let validate = || -> Result<()> {
        if Instant::now() >= deadline {
            bail!("Incomplete annotation deadline exhausted; retained");
        }
        database(&conn, &expected, &annotation, &files, &previous)?;
        evidence(&annotation, deadline)?;
        database(&conn, &expected, &annotation, &files, &previous)
    };
    let _lock = iso_code::lock::StateLock::acquire_existing_checked(
        &annotation.repository.common().join("atlas-operation.lock"),
        5000,
        || validate().map_err(lock_error),
    )?;
    validate()?;
    iso_code::restricted::with_owned_creating_checked(
        owner,
        &annotation.entry,
        || validate().map_err(lock_error),
        || {
            (|| {
                // Keep potentially blocked Git outside SQLite's write
                // transaction. Common and ISO locks already protect Atlas
                // creation; the transaction checks only bounded records
                // and original filesystem identities before its commit.
                validate()?;
                // One durable commit, while holding common then existing ISO lock.
                // No prepared replay, Session update, baseline or binding insert.
                let tx = Transaction::new_unchecked(&conn, TransactionBehavior::Immediate)?;
                database(&tx, &expected, &annotation, &files, &previous)?;
                tx.execute(
                    "INSERT INTO metadata(key,value) VALUES(?1,?2)",
                    params![key, bytes],
                )?;
                let persisted = Some(bytes.clone());
                database(&tx, &expected, &annotation, &files, &persisted)?;
                if !equal(
                    &iso_code::restricted::retained_entry(&annotation.owner.intent)?
                        .context("Creating evidence disappeared before annotation commit")?,
                    &annotation.entry,
                )? {
                    bail!("Creating evidence changed before annotation commit; retained");
                }
                database(&tx, &expected, &annotation, &files, &persisted)?;
                tx.commit()?;
                Ok(())
            })()
            .map_err(lock_error)
        },
    )?;
    Ok(answer(true))
}
