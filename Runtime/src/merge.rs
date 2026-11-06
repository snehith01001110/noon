//! G13-B explicit merge into a local branch, journaled for crash recovery.
//!
//! The merge is the one the user would run: `git merge --no-ff` in the clean worktree
//! where the target branch is checked out, with the user's own configuration and hooks
//! (`--no-verify` only when the user chose Skip hooks). Hooks can take minutes, so an
//! attempt never runs on the control loop: one attempt at a time runs on its own thread
//! under the repository's `atlas-operation.lock`. The journal row is durable before any
//! Git write. Hooks and timestamps make the merge commit's OID unknowable in advance, so
//! outcomes are classified by structure: the target's tip has exactly the parents
//! `[expected_target, expected_source]`. Recovery never re-runs, aborts or resets a merge.
//!
//! Git and its byte-limited output collector outlive a runtime that crashes or quits
//! mid-merge. Both exact process identities are journaled before Git may start; only the
//! collector owns the spool file, so background hooks cannot grow it beyond the cap. The
//! collector writes each read immediately, so stopping it keeps everything it read, and
//! the reason capture was closed early is journaled before Atlas stops it.
//! Startup recovery acquires the repository lock, supervises those exact processes,
//! then classifies. Lock failure reports attention without classifying Git state.
use crate::{
    database::Session,
    integration,
    review::{self, GitReader},
};
use anyhow::{bail, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::Deserialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::VecDeque,
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    os::unix::{ffi::OsStrExt, fs::OpenOptionsExt, process::CommandExt},
    path::{Path, PathBuf},
    process::{Child, Command, ExitStatus, Stdio},
    sync::{Arc, Mutex},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

/// Upper bound for `git merge`, including the repository's hooks.
pub const DEADLINE: Duration = Duration::from_secs(300);
const RESTORE_DEADLINE: Duration = Duration::from_secs(60);
const READ_DEADLINE: Duration = Duration::from_secs(30);
const LOCK_TIMEOUT_MS: u64 = 5000;
const OUTPUT_HEAD: usize = 16 * 1024;
const OUTPUT_TAIL: usize = 48 * 1024;
/// Maximum captured spool size; reaching this cap closes the output pipe.
const SPOOL_LIMIT: u64 = 64 * 1024 * 1024;
/// A background hook may keep stdout open after Git exits; allow it a short drain.
const OUTPUT_GRACE: Duration = Duration::from_secs(2);

pub const SCHEMA: &str = "CREATE TABLE integrations(
    request_id TEXT PRIMARY KEY,
    session_id TEXT NOT NULL REFERENCES sessions(id),
    project_id TEXT NOT NULL REFERENCES projects(id),
    target_ref TEXT NOT NULL,
    expected_source TEXT NOT NULL,
    expected_target TEXT NOT NULL,
    skip_hooks INTEGER NOT NULL,
    worktree TEXT,
    state TEXT NOT NULL,
    reason TEXT,
    detail TEXT,
    result_commit TEXT,
    result_tree TEXT,
    preflight_tree TEXT,
    output TEXT,
    output_truncated INTEGER NOT NULL DEFAULT 0,
    output_sha256 TEXT,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    git_pid INTEGER,
    git_started INTEGER,
    output_pid INTEGER,
    output_started INTEGER,
    output_cutoff TEXT,
    repository_identity TEXT,
    worktree_identity TEXT);
CREATE INDEX integrations_session ON integrations(session_id, created_at);";

/// Adds process identity and capture cutoff columns to data from earlier schema-5 runtimes.
pub fn migrate(conn: &Connection) -> Result<()> {
    for (column, kind) in [
        ("git_pid", "INTEGER"),
        ("git_started", "INTEGER"),
        ("output_pid", "INTEGER"),
        ("output_started", "INTEGER"),
        ("output_cutoff", "TEXT"),
        ("repository_identity", "TEXT"),
        ("worktree_identity", "TEXT"),
    ] {
        let present: i64 = conn.query_row(
            "SELECT COUNT(*) FROM pragma_table_info('integrations') WHERE name=?1",
            [column],
            |r| r.get(0),
        )?;
        if present == 0 {
            conn.execute_batch(&format!(
                "ALTER TABLE integrations ADD COLUMN {column} {kind}"
            ))?;
        }
    }
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    /// Session ID.
    pub id: String,
    pub target_ref: String,
    pub expected_source: String,
    pub expected_target: String,
    pub request_id: String,
    #[serde(default)]
    pub skip_hooks: bool,
}
impl Request {
    /// Normalizes the target to `refs/heads/<name>` and rejects malformed identities.
    pub fn validate(mut self) -> Result<Self> {
        uuid::Uuid::parse_str(&self.request_id).context("request_id must be a UUID")?;
        self.target_ref = integration::target_ref(&self.target_ref)?;
        for oid in [&self.expected_source, &self.expected_target] {
            if !matches!(oid.len(), 40 | 64) || !oid.bytes().all(|b| b.is_ascii_hexdigit()) {
                bail!("Expected commits must be full object IDs");
            }
        }
        Ok(self)
    }
}

const COLUMNS: &str =
    "request_id,session_id,project_id,target_ref,expected_source,expected_target,\
    skip_hooks,worktree,state,reason,detail,result_commit,result_tree,preflight_tree,output,\
    output_truncated,output_sha256,created_at,updated_at";

fn to_json(r: &rusqlite::Row) -> rusqlite::Result<Value> {
    let result_tree: Option<String> = r.get(12)?;
    let preflight_tree: Option<String> = r.get(13)?;
    let matches = match (&result_tree, &preflight_tree) {
        (Some(a), Some(b)) => Some(a == b),
        _ => None,
    };
    Ok(json!({
        "request_id": r.get::<_, String>(0)?,
        "session_id": r.get::<_, String>(1)?,
        "project_id": r.get::<_, String>(2)?,
        "target_ref": r.get::<_, String>(3)?,
        "expected_source": r.get::<_, String>(4)?,
        "expected_target": r.get::<_, String>(5)?,
        "skip_hooks": r.get::<_, bool>(6)?,
        "worktree": r.get::<_, Option<String>>(7)?,
        "state": r.get::<_, String>(8)?,
        "reason": r.get::<_, Option<String>>(9)?,
        "detail": r.get::<_, Option<String>>(10)?,
        "result_commit": r.get::<_, Option<String>>(11)?,
        "result_tree": result_tree,
        "preflight_tree": preflight_tree,
        "tree_matches_preflight": matches,
        "output": r.get::<_, Option<String>>(14)?,
        "output_truncated": r.get::<_, bool>(15)?,
        "output_sha256": r.get::<_, Option<String>>(16)?,
        "created_at": r.get::<_, i64>(17)?,
        "updated_at": r.get::<_, i64>(18)?,
    }))
}

pub fn row(conn: &Connection, request_id: &str) -> Result<Option<Value>> {
    Ok(conn
        .query_row(
            &format!("SELECT {COLUMNS} FROM integrations WHERE request_id=?1"),
            [request_id],
            to_json,
        )
        .optional()?)
}

/// Recent attempts without their output, newest first, for the session list label.
pub fn recent(conn: &Connection) -> Result<Vec<Value>> {
    let mut stmt = conn.prepare(&format!(
        "SELECT {COLUMNS} FROM integrations ORDER BY created_at DESC, rowid DESC LIMIT 256"
    ))?;
    let rows = stmt.query_map([], to_json)?;
    rows.map(|row| {
        let mut value = row?;
        if let Some(object) = value.as_object_mut() {
            for key in ["output", "output_sha256", "detail"] {
                object.remove(key);
            }
        }
        Ok(value)
    })
    .collect()
}

/// Every (session, target) a completed attempt merged into, for "Integrated into"
/// labels; unlike `recent`, not limited to the latest attempts.
pub fn integrated(conn: &Connection) -> Result<Vec<Value>> {
    let mut stmt = conn.prepare(
        "SELECT DISTINCT session_id,target_ref FROM integrations \
         WHERE state='completed' ORDER BY session_id,target_ref",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok(json!({"session_id": r.get::<_, String>(0)?, "target_ref": r.get::<_, String>(1)?}))
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// Inserts the `requested` row, or returns the existing row for a repeated request ID.
/// The boolean is true when a new attempt must start.
pub fn begin(
    conn: &Connection,
    request: &Request,
    session: &Session,
    identity: Option<&crate::repository_identity::Repository>,
) -> Result<(Value, bool)> {
    let tx = conn.unchecked_transaction()?;
    if let Some(existing) = row(&tx, &request.request_id)? {
        let same = existing["session_id"] == request.id.as_str()
            && existing["target_ref"] == request.target_ref.as_str()
            && existing["expected_source"] == request.expected_source.as_str()
            && existing["expected_target"] == request.expected_target.as_str()
            && existing["skip_hooks"] == request.skip_hooks;
        if !same {
            bail!("This merge request ID was already used for a different merge");
        }
        return Ok((existing, false));
    }
    let identity = identity.context("A new merge requires historical repository identity")?;
    identity.validate()?;
    let now = crate::protocol::now();
    tx.execute(
        "INSERT INTO integrations(request_id,session_id,project_id,target_ref,expected_source,\
         expected_target,skip_hooks,state,created_at,updated_at,repository_identity) VALUES(?1,?2,?3,?4,?5,?6,?7,'requested',?8,?8,?9)",
        params![
            request.request_id,
            request.id,
            session.project_id,
            request.target_ref,
            request.expected_source,
            request.expected_target,
            request.skip_hooks,
            now,
            serde_json::to_string(identity)?
        ],
    )?;
    let value = row(&tx, &request.request_id)?.context("Merge journal row missing")?;
    tx.commit()?;
    Ok((value, true))
}

/// Unfinished attempts that recovery must classify, with the journaled Git process.
pub fn pending(conn: &Connection) -> Result<Vec<Value>> {
    let mut stmt = conn.prepare(&format!(
        "SELECT {COLUMNS},git_pid,git_started,output_pid,output_started,output_cutoff,\
         CASE WHEN length(CAST(repository_identity AS BLOB))<=16384 THEN repository_identity ELSE 'oversized' END,\
         CASE WHEN length(CAST(worktree_identity AS BLOB))<=16384 THEN worktree_identity ELSE 'oversized' END FROM integrations \
         WHERE state IN ('requested','merging') ORDER BY created_at"
    ))?;
    let rows = stmt.query_map([], |r| {
        let mut value = to_json(r)?;
        value["git_pid"] = json!(r.get::<_, Option<i64>>(19)?);
        value["git_started"] = json!(r.get::<_, Option<i64>>(20)?);
        value["output_pid"] = json!(r.get::<_, Option<i64>>(21)?);
        value["output_started"] = json!(r.get::<_, Option<i64>>(22)?);
        value["output_cutoff"] = json!(r.get::<_, Option<String>>(23)?);
        value["repository_identity"] = json!(r.get::<_, Option<String>>(24)?);
        value["worktree_identity"] = json!(r.get::<_, Option<String>>(25)?);
        Ok(value)
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// Where an attempt's combined Git and hook output is spooled until it is journaled.
pub fn spool(database: &Path, request_id: &str) -> PathBuf {
    database
        .parent()
        .unwrap_or(Path::new("."))
        .join("merges")
        .join(format!("{request_id}.log"))
}

/// The worker's own connection to the runtime database; the control loop keeps its own.
fn journal(database: &Path) -> Result<Connection> {
    let mut conn = Connection::open(database)?;
    conn.busy_timeout(Duration::from_secs(10))?;
    // Transactions wait for the control loop's writes (see Database::open).
    conn.set_transaction_behavior(rusqlite::TransactionBehavior::Immediate);
    conn.pragma_update(None, "foreign_keys", "ON")?;
    conn.pragma_update(None, "synchronous", "FULL")?;
    Ok(conn)
}

fn mark_merging(conn: &Connection, request_id: &str, plan: &Plan) -> Result<()> {
    let changed = conn.execute(
        "UPDATE integrations SET state='merging',worktree=?2,preflight_tree=?3,updated_at=?4,worktree_identity=?5 \
         WHERE request_id=?1 AND state='requested'",
        params![
            request_id,
            plan.target.worktree.to_string_lossy(),
            plan.preflight_tree,
            crate::protocol::now(),
            serde_json::to_string(&plan.target.worktree_identity)?
        ],
    )?;
    if changed != 1 {
        bail!("Merge journal row is no longer pending");
    }
    Ok(())
}

/// Journals Git's exact process before it may start, so a later runtime can find it.
fn record_process(
    conn: &Connection,
    request_id: &str,
    git: Process,
    output: Process,
) -> Result<()> {
    let changed = conn.execute(
        "UPDATE integrations SET git_pid=?2,git_started=?3,output_pid=?4,output_started=?5,updated_at=?6 \
         WHERE request_id=?1 AND state='merging'",
        params![request_id, git.pid, git.started as i64, output.pid, output.started as i64, crate::protocol::now()],
    )?;
    if changed != 1 {
        bail!("Merge journal row is no longer merging");
    }
    Ok(())
}

/// Durably records why output capture is closing early, before the collector is stopped,
/// so a runtime that crashes before finalizing cannot report the capture as complete.
fn record_cutoff(conn: &Connection, request_id: &str, reason: &'static str) -> Result<()> {
    let changed = conn.execute(
        "UPDATE integrations SET output_cutoff=?2,updated_at=?3 \
         WHERE request_id=?1 AND state='merging'",
        params![request_id, reason, crate::protocol::now()],
    )?;
    if changed != 1 {
        bail!("Merge journal row is no longer merging");
    }
    Ok(())
}

fn finish(conn: &Connection, request_id: &str, outcome: &Outcome) -> Result<()> {
    let output = outcome.output.as_ref();
    conn.execute(
        "UPDATE integrations SET state=?2,reason=?3,detail=?4,result_commit=?5,result_tree=?6,\
         output=?7,output_truncated=?8,output_sha256=?9,updated_at=?10 \
         WHERE request_id=?1 AND state IN ('requested','merging')",
        params![
            request_id,
            outcome.state,
            outcome.reason,
            outcome.detail,
            outcome.result_commit,
            outcome.result_tree,
            output.map(|o| o.text.as_str()),
            output.is_some_and(|o| o.truncated),
            output.map(|o| o.sha256.as_str()),
            crate::protocol::now()
        ],
    )?;
    Ok(())
}

#[derive(Debug, Default)]
pub struct Outcome {
    pub state: &'static str,
    pub reason: Option<&'static str>,
    pub detail: Option<String>,
    pub result_commit: Option<String>,
    pub result_tree: Option<String>,
    output: Option<Captured>,
}
impl Outcome {
    fn new(state: &'static str, reason: &'static str, detail: impl Into<String>) -> Self {
        Self {
            state,
            reason: Some(reason),
            detail: Some(detail.into()),
            ..Self::default()
        }
    }
}

#[derive(Debug, Clone)]
struct Captured {
    text: String,
    truncated: bool,
    sha256: String,
}

/// Where and what to merge, after every pre-merge check passed.
#[derive(Debug, Clone)]
pub struct Target {
    pub worktree: PathBuf,
    pub common: PathBuf,
    pub target_ref: String,
    pub expected_target: String,
    pub expected_source: String,
    pub repository_identity: crate::repository_identity::Repository,
    pub worktree_identity: crate::repository_identity::Worktree,
}
impl Target {
    fn validate(&self) -> Result<()> {
        if self.common != self.repository_identity.common()
            || !self
                .worktree_identity
                .agrees(&self.worktree, &self.target_ref)
        {
            bail!("Merge target contradicts its historical identity");
        }
        self.worktree_identity.validate(&self.repository_identity)
    }
}
#[derive(Debug)]
pub struct Plan {
    pub target: Target,
    pub preflight_tree: Option<String>,
    pub message: String,
    pub skip_hooks: bool,
    /// Combined Git and hook output, spooled to a file that survives the runtime.
    pub log: PathBuf,
}

pub struct Job {
    pub request: Request,
    pub session: Session,
    pub common: PathBuf,
    pub workspaces: Vec<PathBuf>,
    pub database: PathBuf,
    pub repository_identity: crate::repository_identity::Repository,
}

/// Runs one attempt to completion and records its final state. Never panics on Git
/// failures: anything unexpected after the `merging` row is written becomes
/// `needs_attention`, never a silent success.
pub fn run(job: Job, deadline: Duration) {
    let request_id = job.request.request_id.clone();
    let result = (|| -> Result<()> {
        let conn = journal(&job.database)?;
        if let Err(error) = job.repository_identity.validate() {
            return finish(
                &conn,
                &request_id,
                &Outcome::new(
                    "rejected",
                    "repository_identity_unavailable",
                    format!("{error:#}. Nothing was merged."),
                ),
            );
        }
        let outcome = match hold(&job.common, Some(&job.repository_identity)) {
            Err(Locked::Busy) => Outcome::new(
                "rejected",
                "repository_busy",
                "Another Noon operation is using this repository. Nothing was merged; try again.",
            ),
            Err(Locked::Missing) => Outcome::new(
                "rejected",
                "repository_missing",
                format!(
                    "{} no longer exists; the repository was moved or deleted. Nothing was merged.",
                    job.common.display()
                ),
            ),
            Err(Locked::Failed(error)) => Outcome::new(
                "rejected",
                "lock_unavailable",
                format!(
                    "Noon could not acquire {}: {error}. Nothing was merged; fix this error before trying again.",
                    job.common.join("atlas-operation.lock").display()
                ),
            ),
            Ok(_lock) => match prepare(&job) {
                Err(error) => Outcome::new(
                    "rejected",
                    "check_failed",
                    format!("Noon could not verify the merge: {error:#}. Nothing was merged."),
                ),
                Ok(Err(outcome)) => outcome,
                Ok(Ok(plan)) => {
                    mark_merging(&conn, &request_id, &plan)?;
                    let outcome = execute(
                        &plan,
                        deadline,
                        |git, output| record_process(&conn, &request_id, git, output),
                        |reason| record_cutoff(&conn, &request_id, reason),
                    )?;
                    // Finalize while the repository lock is still held.
                    finish(&conn, &request_id, &outcome)?;
                    let _ = fs::remove_file(&plan.log);
                    return Ok(());
                }
            },
        };
        finish(&conn, &request_id, &outcome)
    })();
    if let Err(error) = result {
        // The journal itself failed. Leave the row pending so startup recovery
        // classifies it from Git state rather than guessing here.
        diag!("merge {request_id}: {error:#}");
    }
}

fn rejected(reason: &'static str, detail: impl Into<String>) -> Result<Result<Plan, Outcome>> {
    Ok(Err(Outcome::new("rejected", reason, detail)))
}

fn branch_name(target_ref: &str) -> &str {
    target_ref.strip_prefix("refs/heads/").unwrap_or(target_ref)
}

/// Re-runs the preflight for the exact commits the user confirmed and checks the
/// target worktree. Read-only; any refusal leaves the repository untouched.
fn prepare(job: &Job) -> Result<Result<Plan, Outcome>> {
    job.repository_identity.validate()?;
    let request = &job.request;
    let name = branch_name(&request.target_ref);
    let inspection = integration::inspect(
        job.session.clone(),
        &job.repository_identity,
        Some(request.target_ref.clone()),
        job.workspaces.clone(),
    )?;
    let value = &inspection.value;
    if value["source_commit"] != request.expected_source.as_str() {
        return rejected(
            "source_moved",
            "The session branch has moved since you confirmed. Check again before merging.",
        );
    }
    if value["target_commit"] != request.expected_target.as_str() {
        return rejected(
            "target_moved",
            format!("{name} has moved since you confirmed. Check again before merging."),
        );
    }
    let result = value["result"].as_str().unwrap_or_default();
    if value["reason"] == "untracked_in_target" {
        let path = value["target_untracked"][0].as_str().unwrap_or_default();
        return rejected(
            "untracked_in_target",
            format!("The merge would replace {path}, which Git doesn't track in your checkout (an ignored file keeps no copy). Move it aside first; nothing was changed."),
        );
    }
    if result != "clean" {
        let reason = value["reason"]
            .as_str()
            .map(|r| format!(" ({r})"))
            .unwrap_or_default();
        return rejected(
            "not_clean",
            format!("The merge check is now {result}{reason}. Only a clean check can merge."),
        );
    }
    match value["target_checkout"].as_str() {
        Some("project_root" | "linked_worktree") => {}
        Some("atlas_workspace") => {
            return rejected(
                "target_in_agent_workspace",
                format!("{name} is checked out in an agent workspace. Noon never moves a branch underneath an agent."),
            )
        }
        _ => {
            return rejected(
                "target_not_checked_out",
                format!("Check out {name} to merge. Git merges into a checked-out branch, so your repository's hooks can run."),
            )
        }
    }
    let worktree = inspection
        .worktree
        .context("Target worktree is unavailable")?;
    let reader = GitReader::until(&worktree, Instant::now() + READ_DEADLINE)?;
    if review::verify_identity(&reader, &job.common).is_err() {
        return rejected(
            "identity_changed",
            "The target worktree no longer belongs to this project.",
        );
    }
    if integration::symbolic_head(&reader)?.as_deref() != Some(request.target_ref.as_bytes())
        || integration::commit(&reader, &request.target_ref)?.as_deref()
            != Some(request.expected_target.as_str())
    {
        return rejected(
            "head_mismatch",
            format!(
                "{} is no longer on {name} at the confirmed commit.",
                worktree.display()
            ),
        );
    }
    for state in [
        "MERGE_HEAD",
        "CHERRY_PICK_HEAD",
        "REVERT_HEAD",
        "rebase-merge",
        "rebase-apply",
    ] {
        if git_path(&reader, state)?.exists() {
            return rejected(
                "operation_in_progress",
                format!(
                    "{} has a Git operation in progress ({state}). Finish or abort it first.",
                    worktree.display()
                ),
            );
        }
    }
    let worktree_identity = crate::repository_identity::Worktree::capture(
        &job.repository_identity,
        &worktree,
        &request.target_ref,
    )?;
    if dirty(&worktree)? {
        return rejected(
            "worktree_dirty",
            format!("{} has uncommitted changes to tracked files. Commit or stash them first; nothing was changed.", worktree.display()),
        );
    }
    worktree_identity.validate(&job.repository_identity)?;
    let title = commit_subject(&job.session.title);
    Ok(Ok(Plan {
        target: Target {
            worktree,
            common: job.common.clone(),
            target_ref: request.target_ref.clone(),
            expected_target: request.expected_target.clone(),
            expected_source: request.expected_source.clone(),
            repository_identity: job.repository_identity.clone(),
            worktree_identity,
        },
        preflight_tree: inspection.tree,
        message: format!(
            "Merge Noon session \"{}\" into {name}\n\nAtlas-Session: {}\nAtlas-Source: {}",
            title, job.session.id, request.expected_source
        ),
        skip_hooks: request.skip_hooks,
        log: spool(&job.database, &request.request_id),
    }))
}

fn git_path(reader: &GitReader, name: &str) -> Result<PathBuf> {
    Ok(PathBuf::from(reader.text(&[
        "rev-parse",
        "--path-format=absolute",
        "--git-path",
        name,
    ])?))
}

/// Git as the user runs it: their configuration, filters and hooks. Inherited `GIT_*`
/// variables are removed so nothing redirects the command to another repository, and
/// nothing can wait for a terminal or editor.
fn user_git(dir: &Path) -> Command {
    let mut command = user_command("/usr/bin/git");
    command.arg("-C").arg(dir);
    command
}

pub(crate) fn user_command(program: impl AsRef<std::ffi::OsStr>) -> Command {
    let mut command = Command::new(program);
    for (key, _) in std::env::vars_os() {
        if key.as_bytes().starts_with(b"GIT_") {
            command.env_remove(key);
        }
    }
    command
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_EDITOR", "true")
        .env("GIT_SEQUENCE_EDITOR", "true")
        .env("GIT_MERGE_AUTOEDIT", "no")
        .stdin(Stdio::null())
        .process_group(0);
    command
}

/// Tracked changes in the worktree, read with the user's configuration and without
/// refreshing the index.
fn dirty(worktree: &Path) -> Result<bool> {
    let mut command = user_git(worktree);
    command.env("GIT_OPTIONAL_LOCKS", "0").args([
        "status",
        "--porcelain=v2",
        "-z",
        "--untracked-files=no",
        "--ignore-submodules=none",
    ]);
    let ran = capture(command, READ_DEADLINE)?;
    if ran.stopped.is_some() || !ran.status.is_some_and(|s| s.success()) {
        bail!("git status failed: {}", ran.output.text.trim());
    }
    Ok(!ran.raw_empty)
}

struct Ran {
    status: Option<ExitStatus>,
    /// Why Atlas stopped the command: `hook_timeout` or `output_limit`.
    stopped: Option<&'static str>,
    output: Captured,
    raw_empty: bool,
}

#[derive(Default)]
struct Pump {
    head: Vec<u8>,
    tail: VecDeque<u8>,
    total: usize,
    digest: Sha256,
}
impl Pump {
    fn push(&mut self, bytes: &[u8]) {
        self.digest.update(bytes);
        self.total += bytes.len();
        for &byte in bytes {
            if self.head.len() < OUTPUT_HEAD {
                self.head.push(byte);
            } else {
                if self.tail.len() == OUTPUT_TAIL {
                    self.tail.pop_front();
                }
                self.tail.push_back(byte);
            }
        }
    }
    fn captured(&self) -> Captured {
        let truncated = self.total > OUTPUT_HEAD + OUTPUT_TAIL;
        let mut bytes = self.head.clone();
        if truncated {
            bytes.extend_from_slice(b"\n[... output truncated ...]\n");
        }
        bytes.extend(self.tail.iter());
        Captured {
            text: String::from_utf8_lossy(&bytes).into_owned(),
            truncated,
            sha256: format!("{:x}", self.digest.clone().finalize()),
        }
    }
}

/// The bounded summary of a spooled output file; `None` when there is none.
fn read_spool(path: &Path) -> Option<Captured> {
    let file = File::open(path).ok()?;
    // Read one finite publication, even for an old runtime's oversized/growing log.
    let length = file.metadata().ok()?.len().min(SPOOL_LIMIT);
    let mut file = file.take(length);
    let mut pump = Pump::default();
    let mut buffer = [0u8; 65536];
    let end = Instant::now() + READ_DEADLINE;
    while Instant::now() < end {
        match file.read(&mut buffer) {
            Ok(0) => break,
            Ok(n) => pump.push(&buffer[..n]),
            Err(_) => return None,
        }
    }
    Some(pump.captured())
}

/// An exact process identity, never a PID alone.
#[derive(Clone, Copy)]
pub struct Process {
    pid: u32,
    started: u64,
}
impl Process {
    fn child(child: &Child) -> Result<Self> {
        Ok(Self {
            pid: child.id(),
            started: process_started(child.id()).context("merge process is not running")?,
        })
    }
    fn alive(self) -> bool {
        process_started(self.pid) == Some(self.started)
    }
    fn stop(self) {
        if self.alive() {
            unsafe {
                libc::kill(-(self.pid as i32), libc::SIGKILL);
            }
        }
    }
}

/// Start time of a live process in microseconds since the epoch; `None` when no such
/// process is running. A PID with a different start time is a different process.
#[cfg(target_os = "macos")]
pub(crate) fn process_started(pid: u32) -> Option<u64> {
    const SZOMB: u32 = 5;
    let mut info: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as i32;
    let read = unsafe {
        libc::proc_pidinfo(
            pid as i32,
            libc::PROC_PIDTBSDINFO,
            0,
            &mut info as *mut _ as *mut libc::c_void,
            size,
        )
    };
    (read == size && info.pbi_status != SZOMB)
        .then(|| info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
}
/// Linux (development and CI only; releases are macOS): boot time plus the
/// `starttime` clock ticks from `/proc/<pid>/stat`, at the kernel's resolution.
#[cfg(target_os = "linux")]
pub(crate) fn process_started(pid: u32) -> Option<u64> {
    let stat = fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    // The command name may hold spaces and parentheses; fields resume after the last ')'.
    let mut fields = stat.get(stat.rfind(')')? + 1..)?.split_whitespace();
    if fields.next()? == "Z" {
        return None;
    }
    // `starttime` is field 22; `state` (field 3) was just consumed.
    let ticks: u64 = fields.nth(18)?.parse().ok()?;
    let boot: u64 = fs::read_to_string("/proc/stat")
        .ok()?
        .lines()
        .find_map(|line| line.strip_prefix("btime ")?.trim().parse().ok())?;
    let hertz = u64::try_from(unsafe { libc::sysconf(libc::_SC_CLK_TCK) })
        .ok()
        .filter(|&h| h > 0)?;
    Some(boot * 1_000_000 + ticks * 1_000_000 / hertz)
}

pub(crate) fn now_micros() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_micros() as u64)
}

fn spool_exceeded(path: &Path) -> bool {
    fs::metadata(path).is_ok_and(|m| m.len() >= SPOOL_LIMIT)
}

/// Runs `command` with combined, bounded output and kills its process group at the
/// deadline. Background processes a hook starts may keep the pipe open; they are not
/// waited for beyond a short grace period.
fn capture(mut command: Command, deadline: Duration) -> Result<Ran> {
    let (mut reader, writer) = std::io::pipe()?;
    command.stdout(writer.try_clone()?).stderr(writer);
    let mut child = command.spawn().context("could not start /usr/bin/git")?;
    drop(command);
    let pump = Arc::new(Mutex::new(Pump::default()));
    let sink = Arc::clone(&pump);
    let reading = std::thread::spawn(move || {
        let mut buffer = [0u8; 8192];
        while let Ok(n) = reader.read(&mut buffer) {
            if n == 0 {
                break;
            }
            sink.lock().unwrap().push(&buffer[..n]);
        }
    });
    let end = Instant::now() + deadline;
    let (status, stopped) = loop {
        match child.try_wait() {
            Ok(Some(status)) => break (Some(status), None),
            Ok(None) if Instant::now() < end => std::thread::sleep(Duration::from_millis(20)),
            result => {
                unsafe {
                    libc::kill(-(child.id() as i32), libc::SIGKILL);
                }
                let _ = child.wait();
                result?;
                break (None, Some("hook_timeout"));
            }
        }
    };
    let grace = Instant::now() + Duration::from_secs(2);
    while !reading.is_finished() && Instant::now() < grace {
        std::thread::sleep(Duration::from_millis(10));
    }
    let pump = pump.lock().unwrap();
    Ok(Ran {
        status,
        stopped,
        raw_empty: pump.total == 0,
        output: pump.captured(),
    })
}

/// What the repository shows for an attempt, read without changing anything.
#[derive(Debug)]
struct Observed {
    /// The merge commit and its tree, when the target's tip is exactly that merge.
    merged: Option<(String, String)>,
    /// The target still points at `expected_target`.
    unchanged: bool,
    /// The worktree still has the target checked out.
    on_target: bool,
    merge_head: bool,
    dirty: bool,
    tip: Option<String>,
}

/// How tracked changes are read. A running attempt the user confirmed reads them as the
/// user's Git would; startup recovery runs no repository program (fsmonitor, filters).
#[derive(Clone, Copy)]
enum Status {
    User,
    ReadOnly,
}

fn observe(target: &Target, status: Status) -> Result<Observed> {
    target.validate()?;
    let reader = GitReader::until(&target.worktree, Instant::now() + READ_DEADLINE)?;
    review::verify_identity(&reader, &target.common)?;
    let tip = integration::commit(&reader, &target.target_ref)?;
    let mut merged = None;
    if let Some(tip) = tip.as_deref().filter(|t| *t != target.expected_target) {
        let parents = reader.text(&["rev-list", "--parents", "-n", "1", tip])?;
        let parents: Vec<_> = parents.split(' ').skip(1).collect();
        if parents
            == [
                target.expected_target.as_str(),
                target.expected_source.as_str(),
            ]
        {
            let tree = reader.text(&["rev-parse", &format!("{tip}^{{tree}}")])?;
            merged = Some((tip.to_owned(), tree));
        }
    }
    let dirty = match status {
        Status::User => dirty(&target.worktree)?,
        // With filters disabled a filtered file can read as clean or changed, so it
        // counts as changed: recovery then asks for attention instead of guessing.
        Status::ReadOnly => {
            reader.has_filtered_tracked_files()? || {
                let (_, changes, truncated) = reader.status_bytes(
                    &[
                        "status",
                        "--porcelain=v2",
                        "-z",
                        "--untracked-files=no",
                        "--ignore-submodules=none",
                    ],
                    4096,
                )?;
                truncated || !changes.is_empty()
            }
        }
    };
    target.validate()?;
    Ok(Observed {
        merged,
        unchanged: tip.as_deref() == Some(target.expected_target.as_str()),
        on_target: integration::symbolic_head(&reader)?.as_deref()
            == Some(target.target_ref.as_bytes()),
        merge_head: git_path(&reader, "MERGE_HEAD")?.exists(),
        dirty,
        tip,
    })
}

/// Waits for the shell to read "go", then becomes `git merge` in the same process, so
/// the PID journaled before "go" is Git's. If the runtime dies first, the shell reads
/// end-of-file and exits without running Git.
const HANDSHAKE: &str = r#"IFS= read -r go && [ "$go" = go ] && exec "$@" </dev/null"#;

fn spawn_merge(plan: &Plan) -> Result<(Child, Child, std::io::PipeWriter)> {
    plan.target.validate()?;
    if let Some(parent) = plan.log.parent() {
        fs::create_dir_all(parent)?;
    }
    let log = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .mode(0o600)
        .open(&plan.log)
        .context("could not create the merge output file")?;
    // Only this trusted collector owns the regular-file descriptor. Git and hook
    // descendants inherit a pipe, so none can grow the spool beyond its byte cap,
    // including after Git or the runtime exits. The collector outlives the runtime too.
    let (output_reader, output_writer) = std::io::pipe()?;
    let mut output_command = user_command(collector_program()?);
    output_command
        .arg("merge-output")
        .stdin(output_reader)
        .stdout(log)
        .stderr(Stdio::null());
    let mut output = output_command
        .spawn()
        .context("could not start merge output collector")?;
    drop(output_command);
    let (go_reader, go_writer) = std::io::pipe()?;
    let mut command = user_command("/bin/sh");
    command
        .args(["-c", HANDSHAKE, "atlas-merge", "/usr/bin/git", "-C"])
        .arg(&plan.target.worktree)
        .args(["merge", "--no-ff", "--no-edit", "-m", &plan.message]);
    if plan.skip_hooks {
        command.arg("--no-verify");
    }
    command
        .arg(&plan.target.expected_source)
        .stdin(go_reader)
        .stdout(output_writer.try_clone()?)
        .stderr(output_writer);
    match command.spawn() {
        Ok(child) => Ok((child, output, go_writer)),
        Err(error) => {
            let _ = output.kill();
            let _ = output.wait();
            Err(error).context("could not start /usr/bin/git")
        }
    }
}

/// The runtime's own executable, which collects merge output (`merge-output`). Unit tests
/// use the runtime binary Cargo builds beside them for the integration tests.
fn collector_program() -> Result<PathBuf> {
    let program = std::env::current_exe()?;
    #[cfg(test)]
    let program = {
        let program = program
            .parent()
            .and_then(Path::parent)
            .context("test binary has no target directory")?
            .join("atlas-runtime");
        tests::require_current_collector(&program);
        program
    };
    Ok(program)
}

/// `atlas-runtime merge-output`: copies standard input to standard output, writing each
/// read before the next and stopping at `SPOOL_LIMIT` bytes. Nothing it has read is held
/// in a buffer, so stopping it never discards output that reached it.
pub fn collect_output() -> Result<()> {
    use std::os::fd::AsFd;
    let mut input = File::from(std::io::stdin().as_fd().try_clone_to_owned()?);
    let mut output = File::from(std::io::stdout().as_fd().try_clone_to_owned()?);
    let mut left = SPOOL_LIMIT;
    let mut buffer = [0u8; 65536];
    while left > 0 {
        let read = match input.read(&mut buffer) {
            Ok(0) => break,
            Ok(read) => read,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error.into()),
        };
        let kept = read.min(left as usize);
        output.write_all(&buffer[..kept])?;
        left -= kept as u64;
    }
    Ok(())
}

/// Drain background hook output for a finite grace period once Git has exited. Before
/// closing capture early, `cutoff` journals why, so the cutoff survives a crash.
fn finish_output(
    output: &mut Child,
    log: &Path,
    cutoff: &mut impl FnMut(&'static str) -> Result<()>,
) -> Option<&'static str> {
    let end = Instant::now() + OUTPUT_GRACE;
    loop {
        let capped = spool_exceeded(log);
        match output.try_wait() {
            Ok(Some(status)) => {
                return if capped {
                    Some("output_limit")
                } else if !status.success() {
                    Some("output_capture_failed")
                } else {
                    None
                }
            }
            Ok(None) if !capped && Instant::now() < end => {
                std::thread::sleep(Duration::from_millis(20));
            }
            _ => {
                let why = if capped {
                    "output_limit"
                } else {
                    "output_background_timeout"
                };
                if let Err(error) = cutoff(why) {
                    // Capture still closes; only a crash before finalizing loses the reason.
                    diag!("merge output cutoff not journaled: {error:#}");
                }
                let _ = output.kill();
                let _ = output.wait();
                return Some(why);
            }
        }
    }
}

/// Waits for the merge process, stopping its process group at the deadline or when its
/// output exceeds the spool limit.
fn wait_merge(
    child: &mut Child,
    log: &Path,
    end: Instant,
) -> (Option<ExitStatus>, Option<&'static str>) {
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return (Some(status), None),
            Ok(None) if Instant::now() < end && !spool_exceeded(log) => {
                std::thread::sleep(Duration::from_millis(20))
            }
            result => {
                let why = if result.is_ok() && spool_exceeded(log) {
                    "output_limit"
                } else {
                    "hook_timeout"
                };
                unsafe {
                    libc::kill(-(child.id() as i32), libc::SIGKILL);
                }
                let _ = child.wait();
                return (None, Some(why));
            }
        }
    }
}

/// Runs the merge and settles it: completed, restored (`failed`), or needs attention.
/// `started` journals Git's process before Git may start; its error means nothing ran.
pub fn execute(
    plan: &Plan,
    deadline: Duration,
    started: impl FnOnce(Process, Process) -> Result<()>,
    mut cutoff: impl FnMut(&'static str) -> Result<()>,
) -> Result<Outcome> {
    let not_started = |error: anyhow::Error| Ran {
        status: None,
        stopped: None,
        raw_empty: true,
        output: Captured {
            text: format!("{error:#}"),
            truncated: false,
            sha256: String::new(),
        },
    };
    let ran = match spawn_merge(plan) {
        Err(error) => not_started(error),
        Ok((mut child, mut output_child, mut go)) => {
            let journaled = Process::child(&child).and_then(|git| {
                Process::child(&output_child).and_then(|output| started(git, output))
            });
            if let Err(error) = journaled {
                // Closing "go" unread makes the shell exit without running Git.
                drop(go);
                let _ = child.wait();
                let _ = finish_output(&mut output_child, &plan.log, &mut |_| Ok(()));
                return Err(error);
            }
            if let Err(error) = plan.target.validate() {
                drop(go);
                let _ = child.wait();
                let _ = finish_output(&mut output_child, &plan.log, &mut cutoff);
                return Ok(Outcome::new(
                    "needs_attention",
                    "repository_identity_unavailable",
                    format!("{error:#}. Git was not started."),
                ));
            }
            let _ = go.write_all(b"go\n");
            drop(go);
            let (status, stopped) = wait_merge(&mut child, &plan.log, Instant::now() + deadline);
            let output_stopped = finish_output(&mut output_child, &plan.log, &mut cutoff);
            let stopped = stopped.or(output_stopped);
            let output = read_output(&plan.log, stopped).unwrap_or(Captured {
                text: String::new(),
                truncated: false,
                sha256: String::new(),
            });
            Ran {
                status,
                stopped,
                raw_empty: output.text.is_empty(),
                output,
            }
        }
    };
    let mut outcome = settle(plan, &ran);
    outcome.output = Some(ran.output);
    Ok(outcome)
}

fn stop_reason(stopped: &str) -> String {
    if stopped == "output_limit" {
        format!(
            "The merge reached the {} MiB output limit; further output was cut off.",
            SPOOL_LIMIT >> 20
        )
    } else if stopped == "output_background_timeout" {
        "A background hook kept output open after Git exited; output capture was closed after two seconds.".into()
    } else if stopped == "output_capture_failed" {
        "The merge output collector failed; output may be incomplete.".into()
    } else {
        format!(
            "The merge did not finish within {} seconds and was stopped.",
            DEADLINE.as_secs()
        )
    }
}

fn settle(plan: &Plan, ran: &Ran) -> Outcome {
    let target = &plan.target;
    if let Err(error) = target.validate() {
        return Outcome::new("needs_attention", "repository_identity_unavailable", format!("{error:#}. Noon did not inspect, restore or quit a merge in the replacement. Inspect the retained original repository in Git."));
    }
    let name = branch_name(&target.target_ref);
    let succeeded = ran.stopped.is_none() && ran.status.is_some_and(|s| s.success());
    let observed = match observe(target, Status::User) {
        Ok(observed) => observed,
        Err(error) => {
            return Outcome::new(
                "needs_attention",
                "not_observed",
                format!("Noon could not read the result in {}: {error:#}. Check {name} in Git before continuing.", target.worktree.display()),
            )
        }
    };
    if let Some((commit, tree)) = observed.merged {
        let mut notes = vec![];
        if let Some(stopped) = ran.stopped {
            notes.push(if stopped == "hook_timeout" {
                "A hook was still running at the deadline and was stopped after the merge commit was created.".to_owned()
            } else {
                stop_reason(stopped)
            });
        } else if !succeeded {
            notes.push(
                "Git reported an error after creating the merge commit; see the output.".to_owned(),
            );
        }
        if plan.preflight_tree.as_deref().is_some_and(|t| t != tree) {
            notes.push(
                "A hook changed the merged files: the commit differs from the checked result."
                    .to_owned(),
            );
        }
        if observed.merge_head {
            // An interrupted post-merge hook leaves MERGE_HEAD behind a finished commit.
            notes.push(match quit(target) {
                Ok(()) => "Cleared Git's leftover merge state (git merge --quit).".to_owned(),
                Err(_) => format!(
                    "Git's merge state remains in {}; run `git merge --quit` there.",
                    target.worktree.display()
                ),
            });
        }
        let locks = leftover_locks(target);
        if !locks.is_empty() {
            notes.push(locks.trim().to_owned());
        }
        return Outcome {
            state: "completed",
            reason: None,
            detail: (!notes.is_empty()).then(|| notes.join(" ")),
            result_commit: Some(commit),
            result_tree: Some(tree),
            output: None,
        };
    }
    if !observed.unchanged || !observed.on_target {
        return Outcome::new(
            "unknown",
            "target_moved_during_merge",
            format!(
                "{name} is now at {} instead of the merge Noon started. Inspect it in Git.",
                observed.tip.as_deref().unwrap_or("an unreadable commit")
            ),
        );
    }
    if succeeded {
        return Outcome::new(
            "unknown",
            "merge_not_found",
            format!("Git reported success, but {name} did not move. Inspect it in Git."),
        );
    }
    let reason = ran.stopped.unwrap_or("merge_failed");
    let why = match ran.stopped {
        Some(stopped) => stop_reason(stopped),
        None => "Git or a repository hook stopped the merge; see the output.".to_owned(),
    };
    if observed.merge_head || observed.dirty {
        // The worktree was verified clean, so these changes are the merge's own.
        // `merge --abort` and `reset --merge` keep unstaged local edits and refuse
        // rather than overwrite them; staged changes, including a hook's `git add`,
        // belong to the attempt and are discarded. Atlas never uses `reset --hard`.
        let restore = if observed.merge_head {
            ["merge", "--abort"]
        } else {
            ["reset", "--merge"]
        };
        // Both compare raw stat data without refreshing it, so a metadata-only change
        // after Git wrote a file (macOS adds extended attributes) reads as a local edit
        // and blocks restoring. Refreshing records stat data only for files whose content
        // still matches; unstaged edits stay protected. Its exit status reports such files.
        let mut refresh = user_git(&target.worktree);
        refresh.args(["update-index", "-q", "--refresh"]);
        if let Err(error) = target.validate() {
            return Outcome::new(
                "needs_attention",
                "repository_identity_unavailable",
                format!("{error:#}. Restore refused."),
            );
        }
        let _ = capture(refresh, RESTORE_DEADLINE);
        let mut command = user_git(&target.worktree);
        command.args(restore);
        if let Err(error) = target.validate() {
            return Outcome::new(
                "needs_attention",
                "repository_identity_unavailable",
                format!("{error:#}. Restore refused."),
            );
        }
        let restored = capture(command, RESTORE_DEADLINE)
            .ok()
            .filter(|r| r.stopped.is_none() && r.status.is_some_and(|s| s.success()))
            .and_then(|_| observe(target, Status::User).ok())
            .is_some_and(|o| o.unchanged && o.on_target && !o.merge_head && !o.dirty);
        if !restored {
            return Outcome::new(
                "needs_attention",
                "restore_unverified",
                format!("{why} Noon could not confirm that {} is back at {name}'s previous commit. Check `git status` there; `git {}` restores it, refusing rather than overwriting unstaged edits, and discards staged changes.{}", target.worktree.display(), restore.join(" "), leftover_locks(target)),
            );
        }
        return Outcome::new(
            "failed",
            reason,
            format!(
                "{why} Noon ran `git {}`; {name} is unchanged.",
                restore.join(" ")
            ),
        );
    }
    Outcome::new("failed", reason, format!("{why} {name} is unchanged."))
}

/// Git lock files a stopped merge can leave behind; they block the user's next Git
/// command until removed, so they are named rather than guessed about.
fn leftover_locks(target: &Target) -> String {
    let Ok(reader) = GitReader::until(&target.worktree, Instant::now() + READ_DEADLINE) else {
        return String::new();
    };
    let mut found: Vec<PathBuf> = ["index.lock", "HEAD.lock"]
        .iter()
        .filter_map(|name| git_path(&reader, name).ok())
        .collect();
    found.push(target.common.join(format!("{}.lock", target.target_ref)));
    let found: Vec<String> = found
        .into_iter()
        .filter(|path| path.exists())
        .map(|path| path.display().to_string())
        .collect();
    if found.is_empty() {
        String::new()
    } else {
        format!(
            " Git lock files remain from the stopped merge: {}. Remove them only if no Git command is running.",
            found.join(", ")
        )
    }
}

fn quit(target: &Target) -> Result<()> {
    target.validate()?;
    let mut command = user_git(&target.worktree);
    command.args(["merge", "--quit"]);
    let ran = capture(command, RESTORE_DEADLINE)?;
    if ran.stopped.is_some() || !ran.status.is_some_and(|s| s.success()) {
        bail!("git merge --quit failed");
    }
    Ok(())
}

/// Classifies attempts left unfinished when Atlas stopped. For an attempt that reached
/// `merging`, it holds the repository's operation lock, waits for a merge the previous
/// runtime left running, and stops one only at that attempt's original deadline, as the
/// runtime would have. Otherwise read-only: it never re-runs, aborts or resets a merge.
pub fn recover(database: &Path, rows: Vec<(Value, PathBuf)>) {
    let Ok(conn) = journal(database) else {
        diag!("merge recovery: database unavailable");
        return;
    };
    for (row, common) in rows {
        let request_id = row["request_id"].as_str().unwrap_or_default().to_owned();
        let log = spool(database, &request_id);
        // `merging` is journaled before Git may start, so a `requested` attempt ran no Git:
        // it needs neither the repository lock nor its state, even if the repository moved.
        let identity = (row["state"] != "requested").then(|| recovery_identity(&row, &common));
        // Do not even write an operation-lock payload in an unverified repository.
        let lock = identity
            .as_ref()
            .and_then(|v| v.as_ref().ok())
            .map(|(repository, _)| hold(&common, Some(repository)));
        let mut cutoff = |reason| record_cutoff(&conn, &request_id, reason);
        let mut outcome = if let Some(Err(error)) = &identity {
            unavailable_recovery(&row, &common, &log, &mut cutoff, error)
        } else {
            match &lock {
                None => classify_recovery(&row, common, None),
                Some(Ok(_lock)) => match recovery_identity(&row, &common) {
                    Ok(_) => recover_one(&row, common, &log, &mut cutoff),
                    Err(error) => unavailable_recovery(&row, &common, &log, &mut cutoff, &error),
                },
                Some(Err(Locked::Missing)) => {
                    // Never recreate a moved or deleted repository; only supervise our processes.
                    let stopped = recover_processes(&row, &log, &mut cutoff);
                    let note = stopped
                        .map(|why| format!(" {}", stop_reason(why)))
                        .unwrap_or_default();
                    let target = row["target_ref"].as_str().unwrap_or_default();
                    let mut outcome = Outcome::new(
                    "unknown",
                    "repository_missing",
                    format!("Noon stopped during this merge, and {} no longer exists; the repository was moved or deleted.{note} Inspect {} where the repository is now.", common.display(), branch_name(target)),
                );
                    outcome.output = read_output(&log, stopped);
                    outcome
                }
                Some(Err(error)) => {
                    // Supervise only our exact processes; without the repository lock,
                    // never classify Git state or attempt to repair it.
                    let stopped = recover_processes(&row, &log, &mut cutoff);
                    let note = stopped
                        .map(|why| format!(" {}", stop_reason(why)))
                        .unwrap_or_default();
                    let mut outcome = Outcome::new(
                    "needs_attention",
                    "recovery_lock_unavailable",
                    format!("Noon could not acquire {}: {error:#}.{note} Inspect this merge in Git after resolving the lock error. Noon did not classify or change the repository.", common.join("atlas-operation.lock").display()),
                );
                    outcome.output = read_output(&log, stopped);
                    outcome
                }
            }
        };
        if outcome.output.is_none() {
            outcome.output = read_spool(&log);
        }
        match finish(&conn, &request_id, &outcome) {
            Ok(()) => {
                let _ = fs::remove_file(&log);
            }
            Err(error) => diag!("merge recovery {request_id}: {error:#}"),
        }
    }
}

fn recovery_identity(
    row: &Value,
    common: &Path,
) -> Result<(
    crate::repository_identity::Repository,
    crate::repository_identity::Worktree,
)> {
    let repository: crate::repository_identity::Repository = crate::repository_identity::decode(row["repository_identity"].as_str().context("Merge has no historical repository identity; explicit project registration cannot supply it")?)?;
    let worktree: crate::repository_identity::Worktree = crate::repository_identity::decode(
        row["worktree_identity"]
            .as_str()
            .context("Merge has no historical target worktree identity")?,
    )?;
    if repository.common() != common
        || !worktree.agrees(
            Path::new(
                row["worktree"]
                    .as_str()
                    .context("Merge target is unrecorded")?,
            ),
            row["target_ref"]
                .as_str()
                .context("Merge target branch is unrecorded")?,
        )
    {
        bail!("Merge journal contradicts its historical repository/worktree identity");
    }
    worktree.validate(&repository)?;
    Ok((repository, worktree))
}

fn unavailable_recovery(
    row: &Value,
    common: &Path,
    log: &Path,
    cutoff: &mut impl FnMut(&'static str) -> Result<()>,
    error: &anyhow::Error,
) -> Outcome {
    // Repository refusal must not abandon exact orphan supervision or bounded output.
    let stopped = recover_processes(row, log, cutoff);
    let note = stopped
        .map(|why| format!(" {}", stop_reason(why)))
        .unwrap_or_default();
    let (state, reason) = if !common.exists() {
        ("unknown", "repository_missing")
    } else {
        ("needs_attention", "repository_identity_unavailable")
    };
    let missing = if !common.exists() {
        " The repository was moved or deleted."
    } else {
        ""
    };
    let mut outcome = Outcome::new(state, reason, format!("Noon could not verify this merge's historical repository identity: {error:#}.{missing}{note} The journal and history are retained; inspect the original repository in Git. Noon did not lock, classify or change the unverified repository."));
    outcome.output = read_output(log, stopped);
    outcome
}

/// Why the repository's operation lock was not acquired.
#[derive(Debug)]
enum Locked {
    /// Another Atlas operation held it for the whole bounded wait.
    Busy,
    /// The repository's Git directory no longer exists.
    Missing,
    /// A permanent error, such as an unwritable lock file.
    Failed(iso_code::error::WorktreeError),
}
impl std::fmt::Display for Locked {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Busy => write!(f, "another Noon operation is using the repository"),
            Self::Missing => write!(f, "the repository's Git directory no longer exists"),
            Self::Failed(error) => write!(f, "{error}"),
        }
    }
}

/// A bounded lock attempt. Permanent I/O errors propagate without retrying, and a
/// moved or deleted repository is reported, never recreated by creating the lock.
fn hold(
    common: &Path,
    identity: Option<&crate::repository_identity::Repository>,
) -> Result<iso_code::lock::StateLock, Locked> {
    use iso_code::error::WorktreeError;
    iso_code::lock::StateLock::acquire_existing_checked(
        &common.join("atlas-operation.lock"),
        LOCK_TIMEOUT_MS,
        || identity.map_or(Ok(()), |value| value.validate_lock()),
    )
    .map_err(|error| match error {
        WorktreeError::StateLockContention { .. } => Locked::Busy,
        WorktreeError::Io(io) if io.kind() == std::io::ErrorKind::NotFound => Locked::Missing,
        error => Locked::Failed(error),
    })
}

/// Waits for the journaled Git process, if it is still the same process. Returns why
/// Atlas stopped it, when it had to.
fn wait_orphan(pid: u32, started: u64, end: u64, log: &Path) -> Option<&'static str> {
    let alive = || process_started(pid) == Some(started);
    while alive() {
        let why = if spool_exceeded(log) {
            "output_limit"
        } else if now_micros() >= end {
            "hook_timeout"
        } else {
            std::thread::sleep(Duration::from_millis(50));
            continue;
        };
        // The shell became Git in its own process group, so its PID is the group.
        if alive() {
            unsafe {
                libc::kill(-(pid as i32), libc::SIGKILL);
            }
        }
        let gone = Instant::now() + Duration::from_secs(5);
        while alive() && Instant::now() < gone {
            std::thread::sleep(Duration::from_millis(20));
        }
        return Some(why);
    }
    None
}

/// A capture cutoff an earlier runtime journaled before stopping its collector.
fn journaled_cutoff(row: &Value) -> Option<&'static str> {
    match row["output_cutoff"].as_str()? {
        "output_limit" => Some("output_limit"),
        "output_background_timeout" => Some("output_background_timeout"),
        "output_capture_failed" => Some("output_capture_failed"),
        _ => None,
    }
}

fn recover_processes(
    row: &Value,
    log: &Path,
    cutoff: &mut impl FnMut(&'static str) -> Result<()>,
) -> Option<&'static str> {
    if row["state"] != "merging" {
        return None;
    }
    let stopped = match (row["git_pid"].as_u64(), row["git_started"].as_u64()) {
        (Some(pid), Some(started)) => wait_orphan(
            pid as u32,
            started,
            started.saturating_add(DEADLINE.as_micros() as u64),
            log,
        ),
        _ => None,
    };
    let mut output_stopped = None;
    if let (Some(pid), Some(started)) = (row["output_pid"].as_u64(), row["output_started"].as_u64())
    {
        let output = Process {
            pid: pid as u32,
            started,
        };
        let end = Instant::now() + OUTPUT_GRACE;
        while output.alive() {
            if spool_exceeded(log) || Instant::now() >= end {
                let why = if spool_exceeded(log) {
                    "output_limit"
                } else {
                    "output_background_timeout"
                };
                if let Err(error) = cutoff(why) {
                    diag!("merge recovery output cutoff not journaled: {error:#}");
                }
                output_stopped = Some(why);
                output.stop();
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    }
    stopped
        .or(output_stopped)
        .or_else(|| journaled_cutoff(row))
        .or_else(|| spool_exceeded(log).then_some("output_limit"))
}

fn read_output(log: &Path, stopped: Option<&str>) -> Option<Captured> {
    read_spool(log).map(|mut output| {
        if stopped.is_some_and(|reason| reason.starts_with("output_")) {
            output.truncated = true;
        }
        output
    })
}

fn recover_one(
    row: &Value,
    common: PathBuf,
    log: &Path,
    cutoff: &mut impl FnMut(&'static str) -> Result<()>,
) -> Outcome {
    let stopped = recover_processes(row, log, cutoff);
    let mut outcome = classify_recovery(row, common, stopped);
    outcome.output = read_output(log, stopped);
    outcome
}

fn classify_recovery(row: &Value, common: PathBuf, stopped: Option<&str>) -> Outcome {
    let text = |key: &str| row[key].as_str().unwrap_or_default().to_owned();
    let name = text("target_ref");
    let name = branch_name(&name).to_owned();
    if row["state"] == "requested" {
        return Outcome::new(
            "abandoned",
            "interrupted_before_merge",
            "Noon stopped before this merge started. Nothing was merged.",
        );
    }
    let stopped_note = stopped
        .map(|why| format!(" {}", stop_reason(why)))
        .unwrap_or_default();
    let Some(worktree) = row["worktree"].as_str() else {
        return Outcome::new(
            "unknown",
            "interrupted",
            "Noon stopped during this merge and its worktree is unrecorded.",
        );
    };
    let (repository_identity, worktree_identity) = match recovery_identity(row, &common) {
        Ok(identity) => identity,
        Err(error) => return Outcome::new("needs_attention", "repository_identity_unavailable", format!("{error:#}. Noon did not classify the unverified repository. Inspect the original repository in Git.{stopped_note}")),
    };
    let target = Target {
        worktree: PathBuf::from(worktree),
        common,
        target_ref: text("target_ref"),
        expected_target: text("expected_target"),
        expected_source: text("expected_source"),
        repository_identity,
        worktree_identity,
    };
    let observed = match observe(&target, Status::ReadOnly) {
        Ok(observed) => observed,
        Err(error) => {
            return Outcome::new(
                "unknown",
                "interrupted",
                format!("Noon stopped during this merge and cannot read {worktree}: {error:#}. Inspect {name} in Git."),
            )
        }
    };
    if let Some((commit, tree)) = observed.merged {
        let mut detail =
            format!("Recovered after Noon stopped: the merge commit exists.{stopped_note}");
        if observed.merge_head {
            detail.push_str(&format!(
                " Git's merge state remains in {worktree}; run `git merge --quit` there."
            ));
        }
        detail.push_str(&leftover_locks(&target));
        return Outcome {
            state: "completed",
            reason: Some("recovered"),
            detail: Some(detail),
            result_commit: Some(commit),
            result_tree: Some(tree),
            output: None,
        };
    }
    if observed.unchanged && observed.on_target {
        if observed.merge_head || observed.dirty {
            return Outcome::new(
                "needs_attention",
                "interrupted",
                format!("Noon stopped while this merge was in progress.{stopped_note} {worktree} still has merge changes; finish or abort them in Git (`git merge --abort`).{}", leftover_locks(&target)),
            );
        }
        return Outcome::new(
            "abandoned",
            "interrupted",
            format!("Noon stopped during this merge before it committed.{stopped_note} {name} is unchanged."),
        );
    }
    Outcome::new(
        "unknown",
        "interrupted",
        format!(
            "Noon stopped during this merge, and {name} has since changed.{stopped_note} Inspect it in Git."
        ),
    )
}

/// The merge commit's name for a task: the first line of its instructions
/// with text, without control characters, at most 120 characters. Lines end
/// where the app's name for the task ends them (Swift's `isNewline`).
fn commit_subject(instructions: &str) -> String {
    let line = instructions
        .split(|c| {
            matches!(
                c,
                '\n' | '\r' | '\u{0B}' | '\u{0C}' | '\u{85}' | '\u{2028}' | '\u{2029}'
            )
        })
        .find(|line| !line.trim().is_empty())
        .unwrap_or_default();
    let subject: String = line
        .trim()
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .take(120)
        .collect();
    subject.trim_end().to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_merge_is_named_by_the_first_line_of_its_instructions() {
        assert_eq!(
            commit_subject("\n  Fix the login bug  \n\nLog:\nerror at x"),
            "Fix the login bug"
        );
        assert_eq!(commit_subject("a\tb\r\nc"), "a b");
        assert_eq!(commit_subject("one\rtwo"), "one");
        assert_eq!(commit_subject("\u{2028}one\u{2029}two"), "one");
        assert_eq!(commit_subject(&"é".repeat(200)), "é".repeat(120));
    }

    fn git(dir: &Path, args: &[&str]) -> String {
        let out = Command::new("/usr/bin/git")
            .arg("-C")
            .arg(dir)
            .args(args)
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8(out.stdout).unwrap().trim().to_owned()
    }

    /// main and side diverge on separate files, so the merge is clean.
    fn fixture() -> (tempfile::TempDir, Plan) {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap().join("repo");
        std::fs::create_dir(&root).unwrap();
        git(&root, &["init", "-q", "-b", "main"]);
        git(&root, &["config", "user.email", "fixture@example.invalid"]);
        git(&root, &["config", "user.name", "Fixture"]);
        std::fs::write(root.join("a"), "base\n").unwrap();
        git(&root, &["add", "a"]);
        git(&root, &["commit", "-qm", "base"]);
        git(&root, &["checkout", "-qb", "side"]);
        std::fs::write(root.join("s"), "side\n").unwrap();
        git(&root, &["add", "s"]);
        git(&root, &["commit", "-qm", "side"]);
        git(&root, &["checkout", "-q", "main"]);
        std::fs::write(root.join("m"), "main\n").unwrap();
        git(&root, &["add", "m"]);
        git(&root, &["commit", "-qm", "main"]);
        let common = PathBuf::from(git(
            &root,
            &["rev-parse", "--path-format=absolute", "--git-common-dir"],
        ))
        .canonicalize()
        .unwrap();
        let plan = Plan {
            target: Target {
                worktree: root.clone(),
                repository_identity: crate::repository_identity::Repository::capture(
                    &root, &common,
                )
                .unwrap(),
                worktree_identity: crate::repository_identity::Worktree::capture(
                    &crate::repository_identity::Repository::capture(&root, &common).unwrap(),
                    &root,
                    "refs/heads/main",
                )
                .unwrap(),
                common,
                target_ref: "refs/heads/main".into(),
                expected_target: git(&root, &["rev-parse", "main"]),
                expected_source: git(&root, &["rev-parse", "side"]),
            },
            preflight_tree: None,
            message: "fixture merge".into(),
            skip_hooks: false,
            log: root.parent().unwrap().join("merges/fixture.log"),
        };
        (dir, plan)
    }

    /// `cargo test --bin atlas-runtime` does not build the runtime binary these tests run as
    /// the collector, so a missing or stale build would test old code. Refuse it.
    pub(super) fn require_current_collector(program: &Path) {
        let modified = |path: &Path| fs::metadata(path).and_then(|m| m.modified());
        let built = modified(program).unwrap_or_else(|_| {
            panic!(
                "{} is missing; run `cargo test` without --bin so Cargo builds the collector",
                program.display()
            )
        });
        let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
        for file in ["main.rs", "merge.rs"] {
            let changed = modified(&source.join(file)).unwrap();
            assert!(
                built >= changed,
                "{} is older than src/{file}; run `cargo test` without --bin so Cargo rebuilds the collector",
                program.display()
            );
        }
    }

    fn hook(plan: &Plan, name: &str, body: &str) {
        let path = plan.target.worktree.join(".git/hooks").join(name);
        std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    }

    #[test]
    fn clean_merge_creates_two_parent_commit() {
        let (_dir, plan) = fixture();
        let outcome = execute(&plan, Duration::from_secs(60), |_, _| Ok(()), |_| Ok(())).unwrap();
        assert_eq!(outcome.state, "completed", "{outcome:?}");
        let commit = outcome.result_commit.unwrap();
        let parents = git(
            &plan.target.worktree,
            &["rev-list", "--parents", "-n", "1", &commit],
        );
        assert_eq!(
            parents,
            format!(
                "{commit} {} {}",
                plan.target.expected_target, plan.target.expected_source
            )
        );
        assert_eq!(git(&plan.target.worktree, &["rev-parse", "main"]), commit);
    }

    #[test]
    fn failing_hook_is_aborted_and_restored() {
        let (_dir, plan) = fixture();
        hook(
            &plan,
            "pre-merge-commit",
            "echo fixture hook refused >&2; exit 1",
        );
        let outcome = execute(&plan, Duration::from_secs(60), |_, _| Ok(()), |_| Ok(())).unwrap();
        assert_eq!(
            (outcome.state, outcome.reason),
            ("failed", Some("merge_failed")),
            "{outcome:?}"
        );
        assert!(outcome
            .output
            .unwrap()
            .text
            .contains("fixture hook refused"));
        let root = &plan.target.worktree;
        assert_eq!(
            git(root, &["rev-parse", "main"]),
            plan.target.expected_target
        );
        assert!(!root.join(".git/MERGE_HEAD").exists());
        assert_eq!(git(root, &["status", "--porcelain"]), "");
    }

    #[test]
    fn hanging_hook_hits_the_deadline_and_is_restored() {
        let (_dir, plan) = fixture();
        hook(&plan, "pre-merge-commit", "sleep 30");
        let started = Instant::now();
        let outcome = execute(&plan, Duration::from_secs(2), |_, _| Ok(()), |_| Ok(())).unwrap();
        assert!(started.elapsed() < Duration::from_secs(20));
        assert_eq!(
            (outcome.state, outcome.reason),
            ("failed", Some("hook_timeout")),
            "{outcome:?}"
        );
        let root = &plan.target.worktree;
        assert_eq!(
            git(root, &["rev-parse", "main"]),
            plan.target.expected_target
        );
        assert_eq!(git(root, &["status", "--porcelain"]), "");
    }

    #[test]
    fn metadata_change_during_a_hook_does_not_block_restoring() {
        // G13B-R14: macOS adds extended attributes to files a GUI app's Git writes, about a
        // second later. That changes only their ctime, which made `reset --merge` refuse
        // ("not uptodate") after a real-time deadline, leaving the merge staged.
        // Git compares ctime in whole seconds, so the change lands in a later second.
        let tag = "sleep 1.2; xattr -w dev.atlas.g13b-r14 1 s";
        for (body, reason) in [
            (format!("{tag}; sleep 30"), "hook_timeout"),
            (format!("{tag}; exit 1"), "merge_failed"),
        ] {
            let (_dir, plan) = fixture();
            hook(&plan, "pre-merge-commit", &body);
            let outcome =
                execute(&plan, Duration::from_secs(2), |_, _| Ok(()), |_| Ok(())).unwrap();
            let root = &plan.target.worktree;
            assert_eq!(
                (outcome.state, outcome.reason),
                ("failed", Some(reason)),
                "{body}: {outcome:?}"
            );
            assert_eq!(
                git(root, &["rev-parse", "main"]),
                plan.target.expected_target
            );
            assert_eq!(git(root, &["status", "--porcelain"]), "", "{body}");
            assert!(!root.join(".git/MERGE_HEAD").exists());
        }
    }

    #[test]
    fn content_change_during_a_hook_is_still_never_overwritten() {
        let (_dir, plan) = fixture();
        hook(&plan, "pre-merge-commit", "echo hook-edit >> s; sleep 30");
        let outcome = execute(&plan, Duration::from_secs(2), |_, _| Ok(()), |_| Ok(())).unwrap();
        let root = &plan.target.worktree;
        assert_eq!(
            (outcome.state, outcome.reason),
            ("needs_attention", Some("restore_unverified")),
            "{outcome:?}"
        );
        assert_eq!(
            fs::read_to_string(root.join("s")).unwrap(),
            "side\nhook-edit\n"
        );
        let detail = outcome.detail.unwrap();
        assert!(detail.contains("git reset --merge"), "{detail}");
        // G13B-R15: Git protects only unstaged edits; the advice must not promise more.
        assert!(
            detail.contains(
                "refusing rather than overwriting unstaged edits, and discards staged changes"
            ),
            "{detail}"
        );
    }

    #[test]
    fn restoring_discards_changes_a_hook_staged() {
        // G13B-R15: a hook that edits and stages a merged file (a formatter's `git add`)
        // made that change part of the attempt; restoring discards it, as the contract says.
        let (_dir, plan) = fixture();
        hook(
            &plan,
            "pre-merge-commit",
            "echo hook-edit >> s; git add s; exit 1",
        );
        let outcome = execute(&plan, Duration::from_secs(5), |_, _| Ok(()), |_| Ok(())).unwrap();
        let root = &plan.target.worktree;
        assert_eq!(
            (outcome.state, outcome.reason),
            ("failed", Some("merge_failed")),
            "{outcome:?}"
        );
        assert!(outcome.detail.unwrap().contains("git merge --abort"));
        assert!(!root.join("s").exists());
        assert_eq!(git(root, &["status", "--porcelain"]), "");
    }

    #[test]
    fn hanging_post_merge_hook_still_completes_and_clears_merge_state() {
        let (_dir, plan) = fixture();
        hook(&plan, "post-merge", "sleep 30");
        let outcome = execute(&plan, Duration::from_secs(2), |_, _| Ok(()), |_| Ok(())).unwrap();
        assert_eq!(outcome.state, "completed", "{outcome:?}");
        assert!(outcome.detail.unwrap().contains("deadline"));
        assert!(!plan.target.worktree.join(".git/MERGE_HEAD").exists());
    }

    #[test]
    fn hook_that_changes_the_tree_is_reported() {
        let (_dir, mut plan) = fixture();
        plan.preflight_tree = Some("0".repeat(40));
        let outcome = execute(&plan, Duration::from_secs(60), |_, _| Ok(()), |_| Ok(())).unwrap();
        assert_eq!(outcome.state, "completed");
        assert!(outcome
            .detail
            .unwrap()
            .contains("differs from the checked result"));
    }

    #[test]
    fn output_is_bounded_and_digested() {
        let mut command = Command::new("/bin/sh");
        command.args([
            "-c",
            "head -c 200000 /dev/zero | tr '\\0' x; echo; echo END",
        ]);
        let ran = capture(command, Duration::from_secs(20)).unwrap();
        assert!(ran.output.truncated);
        assert!(ran.output.text.len() < OUTPUT_HEAD + OUTPUT_TAIL + 64);
        assert!(ran.output.text.trim_end().ends_with("END"));
        assert_eq!(ran.output.sha256.len(), 64);
    }

    #[test]
    fn old_oversized_spool_reads_only_a_finite_prefix() {
        use std::io::{Seek, SeekFrom};
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("old.log");
        let mut file = File::create(&path).unwrap();
        file.set_len(SPOOL_LIMIT + 4096).unwrap();
        file.seek(SeekFrom::Start(SPOOL_LIMIT - 4)).unwrap();
        file.write_all(b"TAIL").unwrap();
        let output = read_spool(&path).unwrap();
        assert!(output.text.ends_with("TAIL"));
        assert!(output.truncated);
        assert_eq!(output.sha256.len(), 64);
        assert!(output.text.len() < OUTPUT_HEAD + OUTPUT_TAIL + 64);
    }

    fn collector(log: &Path) -> (Child, std::io::PipeWriter) {
        let (reader, writer) = std::io::pipe().unwrap();
        let output = Command::new(collector_program().unwrap())
            .arg("merge-output")
            .stdin(reader)
            .stdout(File::create(log).unwrap())
            .process_group(0)
            .spawn()
            .unwrap();
        (output, writer)
    }

    #[test]
    fn collector_with_an_open_background_pipe_keeps_what_it_read_and_journals_first() {
        let dir = tempfile::tempdir().unwrap();
        let log = dir.path().join("output.log");
        let (mut output, mut writer) = collector(&log);
        writer
            .write_all(b"HOOK REFUSED: required validation failed\n")
            .unwrap();
        let process = Process::child(&output).unwrap();
        let mut journaled = vec![];
        let began = Instant::now();
        let stopped = finish_output(&mut output, &log, &mut |reason| {
            // The cutoff is durable before capture closes.
            assert!(
                process.alive(),
                "collector stopped before the cutoff was journaled"
            );
            journaled.push(reason);
            Ok(())
        });
        assert_eq!(stopped, Some("output_background_timeout"));
        assert_eq!(journaled, ["output_background_timeout"]);
        assert!(began.elapsed() < Duration::from_secs(5));
        assert!(output.try_wait().unwrap().is_some());
        // G13B-R8: a buffered collector lost this when it was stopped.
        assert_eq!(
            fs::read_to_string(&log).unwrap(),
            "HOOK REFUSED: required validation failed\n"
        );
        drop(writer);
    }

    #[test]
    fn collector_stops_exactly_at_the_spool_limit() {
        let dir = tempfile::tempdir().unwrap();
        let log = dir.path().join("output.log");
        let (mut output, mut writer) = collector(&log);
        let chunk = vec![b'x'; 1 << 20];
        let mut written = 0u64;
        // The collector exits at the cap and closes the pipe, as `head -c` did.
        while writer.write_all(&chunk).is_ok() {
            written += chunk.len() as u64;
            assert!(
                written <= SPOOL_LIMIT + (8 << 20),
                "collector kept reading past its cap"
            );
        }
        assert!(output.wait().unwrap().success());
        assert_eq!(fs::metadata(&log).unwrap().len(), SPOOL_LIMIT);
        assert_eq!(
            finish_output(&mut output, &log, &mut |_| Ok(())),
            Some("output_limit")
        );
    }

    #[test]
    fn recovery_never_stops_a_different_output_collector_identity() {
        let dir = tempfile::tempdir().unwrap();
        let mut child = Command::new("/bin/sleep")
            .arg("30")
            .process_group(0)
            .spawn()
            .unwrap();
        let process = Process::child(&child).unwrap();
        let row = json!({"state":"merging", "output_pid":process.pid, "output_started":process.started + 1});
        assert_eq!(
            recover_processes(&row, &dir.path().join("missing.log"), &mut |_| Ok(())),
            None
        );
        assert!(child.try_wait().unwrap().is_none());
        child.kill().unwrap();
        child.wait().unwrap();
    }

    #[test]
    fn failing_hook_with_a_background_child_keeps_its_diagnostic() {
        let (_dir, plan) = fixture();
        hook(
            &plan,
            "pre-merge-commit",
            "echo 'HOOK REFUSED: required validation failed' >&2; sleep 30 & exit 1",
        );
        let mut journaled = vec![];
        let outcome = execute(
            &plan,
            Duration::from_secs(20),
            |_, _| Ok(()),
            |reason| {
                journaled.push(reason);
                Ok(())
            },
        )
        .unwrap();
        assert_eq!(
            (outcome.state, outcome.reason),
            ("failed", Some("output_background_timeout")),
            "{outcome:?}"
        );
        assert_eq!(journaled, ["output_background_timeout"]);
        let output = outcome.output.unwrap();
        assert!(output.truncated);
        assert!(
            output
                .text
                .contains("HOOK REFUSED: required validation failed"),
            "{output:?}"
        );
        assert_eq!(
            git(&plan.target.worktree, &["rev-parse", "main"]),
            plan.target.expected_target
        );
    }

    #[test]
    fn recovery_reports_a_journaled_cutoff_after_the_collector_is_gone() {
        let (_dir, plan) = fixture();
        let root = &plan.target.worktree;
        git(
            root,
            &[
                "merge",
                "--no-ff",
                "--no-edit",
                &plan.target.expected_source,
            ],
        );
        fs::create_dir_all(plan.log.parent().unwrap()).unwrap();
        fs::write(&plan.log, "CAPTURE_BEFORE_CUTOFF\n").unwrap();
        // The collector was stopped and the runtime crashed before finalizing: no live
        // process remains and the spool is under the cap, but the cutoff is journaled.
        let row = |cutoff: Option<&str>| {
            json!({"request_id":"r","state":"merging","worktree":root.to_string_lossy(),
                "target_ref":plan.target.target_ref,"expected_target":plan.target.expected_target,
                "expected_source":plan.target.expected_source,"output_cutoff":cutoff,
                "repository_identity":serde_json::to_string(&plan.target.repository_identity).unwrap(),
                "worktree_identity":serde_json::to_string(&plan.target.worktree_identity).unwrap()})
        };
        let recovered = recover_one(
            &row(Some("output_background_timeout")),
            plan.target.common.clone(),
            &plan.log,
            &mut |_| bail!("an earlier runtime already journaled it"),
        );
        assert_eq!(
            (recovered.state, recovered.reason),
            ("completed", Some("recovered"))
        );
        assert!(
            recovered
                .detail
                .as_deref()
                .unwrap()
                .contains("background hook"),
            "{recovered:?}"
        );
        let output = recovered.output.unwrap();
        assert!(output.truncated);
        assert_eq!(output.text, "CAPTURE_BEFORE_CUTOFF\n");
        // Without a journaled cutoff, a finished collector means capture completed.
        let complete = recover_one(&row(None), plan.target.common, &plan.log, &mut |_| Ok(()));
        assert!(!complete.output.unwrap().truncated);
    }

    #[test]
    fn noisy_failing_hook_stops_at_the_output_cap_and_restores() {
        let (_dir, plan) = fixture();
        hook(
            &plan,
            "pre-merge-commit",
            "/usr/bin/head -c 73400320 /dev/zero; exit 1",
        );
        let outcome = execute(&plan, Duration::from_secs(20), |_, _| Ok(()), |_| Ok(())).unwrap();
        assert_eq!(
            (outcome.state, outcome.reason),
            ("failed", Some("output_limit")),
            "{outcome:?}"
        );
        assert!(fs::metadata(&plan.log).unwrap().len() <= SPOOL_LIMIT);
        assert_eq!(
            git(&plan.target.worktree, &["rev-parse", "main"]),
            plan.target.expected_target
        );
        assert_eq!(git(&plan.target.worktree, &["status", "--porcelain"]), "");
    }

    #[test]
    fn recovery_classifies_by_structure_and_never_merges() {
        let (_dir, plan) = fixture();
        let common = plan.target.common.clone();
        let row = |state: &str| {
            json!({"request_id":"r","state":state,"worktree":plan.target.worktree.to_string_lossy(),
                "target_ref":plan.target.target_ref,"expected_target":plan.target.expected_target,
                "expected_source":plan.target.expected_source,
                "repository_identity":serde_json::to_string(&plan.target.repository_identity).unwrap(),
                "worktree_identity":serde_json::to_string(&plan.target.worktree_identity).unwrap()})
        };
        assert_eq!(
            recover_one(
                &row("requested"),
                common.clone(),
                &plan.log,
                &mut |_| Ok(())
            )
            .state,
            "abandoned"
        );
        assert_eq!(
            recover_one(&row("merging"), common.clone(), &plan.log, &mut |_| Ok(())).state,
            "abandoned"
        );
        let root = &plan.target.worktree;
        assert_eq!(
            git(root, &["rev-parse", "main"]),
            plan.target.expected_target,
            "recovery merged"
        );
        // Merge state present, nothing committed: needs attention, left as is.
        hook(&plan, "commit-msg", "exit 1");
        let _ = Command::new("/usr/bin/git")
            .arg("-C")
            .arg(root)
            .args([
                "merge",
                "--no-ff",
                "--no-edit",
                &plan.target.expected_source,
            ])
            .output();
        assert!(root.join(".git/MERGE_HEAD").exists());
        assert_eq!(
            recover_one(&row("merging"), common.clone(), &plan.log, &mut |_| Ok(())).state,
            "needs_attention"
        );
        assert!(
            root.join(".git/MERGE_HEAD").exists(),
            "recovery aborted a merge"
        );
        git(root, &["merge", "--abort"]);
        std::fs::remove_file(root.join(".git/hooks/commit-msg")).unwrap();
        git(
            root,
            &[
                "merge",
                "--no-ff",
                "--no-edit",
                &plan.target.expected_source,
            ],
        );
        let recovered = recover_one(&row("merging"), common.clone(), &plan.log, &mut |_| Ok(()));
        assert_eq!(recovered.state, "completed");
        assert_eq!(
            recovered.result_commit.unwrap(),
            git(root, &["rev-parse", "main"])
        );
        git(root, &["commit", "-q", "--allow-empty", "-m", "later"]);
        assert_eq!(
            recover_one(&row("merging"), common, &plan.log, &mut |_| Ok(())).state,
            "unknown"
        );
    }

    #[test]
    fn operation_lock_never_recreates_a_moved_repository_and_names_permanent_errors() {
        let dir = tempfile::tempdir().unwrap();
        let moved = dir.path().join("project/.git");
        assert!(matches!(hold(&moved, None), Err(Locked::Missing)));
        assert!(
            !dir.path().join("project").exists(),
            "locking recreated the repository"
        );
        // A permanent error is not contention: it is reported at once, with its cause.
        let common = dir.path().join("repo/.git");
        fs::create_dir_all(common.join("atlas-operation.lock")).unwrap();
        let began = Instant::now();
        assert!(matches!(hold(&common, None), Err(Locked::Failed(_))));
        assert!(began.elapsed() < Duration::from_secs(1));
        fs::remove_dir(common.join("atlas-operation.lock")).unwrap();
        let held = hold(&common, None).unwrap();
        assert!(matches!(hold(&common, None), Err(Locked::Busy)));
        drop(held);
    }

    #[test]
    fn journal_failure_before_go_runs_nothing() {
        let (_dir, plan) = fixture();
        hook(
            &plan,
            "pre-merge-commit",
            "touch \"$GIT_DIR/../../hook-ran\"",
        );
        let error = execute(
            &plan,
            Duration::from_secs(60),
            |_, _| bail!("journal down"),
            |_| Ok(()),
        );
        assert!(error.is_err());
        let root = &plan.target.worktree;
        assert_eq!(
            git(root, &["rev-parse", "main"]),
            plan.target.expected_target
        );
        assert_eq!(git(root, &["status", "--porcelain"]), "");
        assert!(!root.parent().unwrap().join("hook-ran").exists());
    }

    #[test]
    fn orphan_wait_checks_identity_and_enforces_the_original_deadline() {
        let dir = tempfile::tempdir().unwrap();
        let log = dir.path().join("orphan.log");
        let mut child = Command::new("/bin/sleep")
            .arg("30")
            .process_group(0)
            .spawn()
            .unwrap();
        let pid = child.id();
        let started = process_started(pid).unwrap();
        // A different start time is a different process: never waited for or stopped.
        assert_eq!(wait_orphan(pid, started + 1, u64::MAX, &log), None);
        assert!(
            child.try_wait().unwrap().is_none(),
            "stopped another process"
        );
        // The same process past its original deadline is stopped, as the runtime would.
        let begun = Instant::now();
        // `wait_orphan` polls our own unreaped child, which stays a zombie until waited.
        let waiter = std::thread::spawn(move || child.wait().unwrap());
        assert_eq!(
            wait_orphan(pid, started, now_micros(), &log),
            Some("hook_timeout")
        );
        assert!(!waiter.join().unwrap().success());
        assert!(begun.elapsed() < Duration::from_secs(5));
        assert_eq!(process_started(pid), None);
    }

    #[test]
    fn deadline_kill_that_leaves_a_git_lock_needs_attention() {
        let (_dir, plan) = fixture();
        // Git holds refs/heads/main.lock while reference-transaction runs `prepared`.
        hook(
            &plan,
            "reference-transaction",
            "[ \"$1\" = prepared ] && grep -q refs/heads/main && sleep 30; exit 0",
        );
        let outcome = execute(&plan, Duration::from_secs(2), |_, _| Ok(()), |_| Ok(())).unwrap();
        let root = &plan.target.worktree;
        assert_eq!(
            git(root, &["rev-parse", "main"]),
            plan.target.expected_target
        );
        assert!(root.join(".git/refs/heads/main.lock").exists());
        assert_eq!(
            (outcome.state, outcome.reason),
            ("needs_attention", Some("restore_unverified")),
            "{outcome:?}"
        );
        assert!(outcome.detail.unwrap().contains("main.lock"));
    }

    #[test]
    fn completed_merge_warns_about_a_lock_left_by_its_post_merge_hook() {
        let (_dir, plan) = fixture();
        let marker = plan.target.worktree.join(".git/post.started");
        hook(&plan, "reference-transaction", &format!(
            "if [ \"$1\" = prepared ] && [ -f \"{}\" ] && grep -q refs/heads/main; then sleep 30; fi; exit 0",
            marker.display(),
        ));
        hook(
            &plan,
            "post-merge",
            &format!(
                "touch \"{}\"; /usr/bin/git update-ref refs/heads/main HEAD",
                marker.display(),
            ),
        );
        let outcome = execute(&plan, Duration::from_secs(2), |_, _| Ok(()), |_| Ok(())).unwrap();
        assert_eq!(outcome.state, "completed", "{outcome:?}");
        assert!(plan
            .target
            .worktree
            .join(".git/refs/heads/main.lock")
            .exists());
        assert!(outcome.detail.unwrap().contains("main.lock"));
    }
}
