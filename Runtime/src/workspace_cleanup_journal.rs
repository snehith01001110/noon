//! What Noon remembers of a workspace that was freed or is being deleted
//! (`workspace_discard` does the deleting), and the request that asks for it.
//!
//! Up to 0.6.0 a cleanup deleted a workspace in place and kept a journal; one
//! stopped partway stayed so for good. `settle` turns each such record into
//! what is true now, once, at the start (NL2).
use crate::{
    database::{Database, Session},
    workspace_reconciliation::text,
};
use anyhow::{bail, Context, Result};
use rusqlite::{params, Connection, Transaction};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Clone, Debug, Deserialize)]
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
    pub(crate) fn validate(&self, expected: &Session) -> Result<()> {
        crate::ids::Uuid::parse_str(&self.request_id)?;
        crate::ids::Uuid::parse_str(&self.session_id)?;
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

/// A freed workspace, its task's record kept: written once its folder,
/// registration, ISO entry and branch are gone.
const FREED: &str = "workspace_freed:";
/// A workspace an earlier version deleted part of.
const INTERRUPTED: &str = "workspace_interrupted:";
/// An earlier version's record of a cleanup.
const EARLIER: &str = "workspace_cleanup:";

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Freed {
    version: u32,
    /// What was kept and why, when anything was.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    note: Option<String>,
}
/// The deletion was allowed when it began (its work was in `target`), and is
/// finished by itself while that is still so.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Interrupted {
    version: u32,
    pub target: Option<String>,
}

fn put(tx: &Transaction, key: &str, value: &impl Serialize) -> Result<()> {
    tx.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        params![key, serde_json::to_string(value)?],
    )?;
    Ok(())
}

/// Records that the workspace is freed; whatever else was noted of it goes.
pub fn record_freed(tx: &Transaction, session_id: &str, note: Option<String>) -> Result<()> {
    put(
        tx,
        &format!("{FREED}{session_id}"),
        &Freed { version: 1, note },
    )?;
    tx.execute(
        "DELETE FROM metadata WHERE key IN (?1,?2,?3,?4,?5)",
        params![
            format!("{EARLIER}{session_id}"),
            format!("{INTERRUPTED}{session_id}"),
            format!("auto_free_merged:{session_id}"),
            format!("auto_free_look:{session_id}"),
            format!("auto_free_keep:{session_id}")
        ],
    )?;
    Ok(())
}

/// Whether this task's workspace and its Git bookkeeping are gone (CL5): only
/// then may its record be deleted for good.
pub fn fully_removed(conn: &Connection, session_id: &str) -> Result<bool> {
    Ok(text(conn, &format!("{FREED}{session_id}"))?.is_some())
}

/// Whether an earlier version deleted part of this workspace: its missing
/// files are Noon's doing, not work.
pub fn interrupted(conn: &Connection, session_id: &str) -> Result<Option<Interrupted>> {
    text(conn, &format!("{INTERRUPTED}{session_id}"))?
        .map(|raw| serde_json::from_str(&raw).context("Cleanup record unreadable"))
        .transpose()
}

/// NL2: earlier versions' journals, read once. A finished one is a freed
/// workspace; one that had deleted nothing is forgotten; any other left the
/// workspace, or its registration and branch, half deleted.
pub fn settle(db: &Database) -> Result<()> {
    let earlier: Vec<(String, String)> = db
        .0
        .prepare("SELECT key,value FROM metadata WHERE key >= ?1 AND key < 'workspace_cleanup;'")?
        .query_map([EARLIER], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?;
    for (key, raw) in earlier {
        let id = &key[EARLIER.len()..];
        let record: Value = serde_json::from_str(&raw).unwrap_or_default();
        let phase = &record["phase"];
        let outcome = &phase["outcome"];
        let tx = db.0.unchecked_transaction()?;
        match (phase["phase"].as_str(), outcome["kind"].as_str()) {
            _ if db.session(id).is_err() => {}
            (Some("Completed"), Some("RemovedAll")) => {
                let note = outcome["branch_retained"]
                    .as_str()
                    .map(|why| format!("Its branch was kept: {why}."));
                record_freed(&tx, id, note)?;
            }
            (Some("Requested"), _) | (Some("Completed"), Some("Retained")) => {}
            // `Deleting`, `Uncertain`, `Readmitting`, `Forgetting`, a version 1
            // cleanup (files only), and what can't be read.
            _ => {
                let target = record["request"]["target_ref"].as_str().map(str::to_owned);
                let half = Interrupted { version: 1, target };
                put(&tx, &format!("{INTERRUPTED}{id}"), &half)?;
                diag!(
                    "the cleanup of {id} an earlier version left unfinished is finished by itself"
                );
            }
        }
        tx.execute("DELETE FROM metadata WHERE key=?1", [&key])?;
        tx.commit()?;
    }
    Ok(())
}

/// What a freed task's workspace says of itself.
pub fn freed_message(note: Option<&str>) -> String {
    match note {
        None => {
            "Workspace removed, with its branch and Git registration. Task history is kept.".into()
        }
        Some(note) => format!("Workspace removed. {note} Task history is kept."),
    }
}

/// `not_requested`, `removed`, `finishing` (being deleted) or `needs_attention`
/// (half deleted by an earlier version).
pub fn status(conn: &Connection, session_id: &str) -> Result<Value> {
    crate::ids::Uuid::parse_str(session_id)?;
    let unfinished = format!("{}{session_id}", crate::workspace_discard::INTENT);
    let (kind, message) = if let Some(raw) = text(conn, &format!("{FREED}{session_id}"))? {
        let freed: Freed = serde_json::from_str(&raw).context("Cleanup record unreadable")?;
        ("removed", freed_message(freed.note.as_deref()))
    } else if text(conn, &unfinished)?.is_some() {
        (
            "finishing",
            "Noon is deleting this workspace, and finishes by itself if it is interrupted.".into(),
        )
    } else if interrupted(conn, session_id)?.is_some() {
        (
            "needs_attention",
            "An earlier version of Noon stopped partway through deleting this workspace. Noon deletes the rest by itself unless it holds work; to delete it now with whatever it holds, remove the task.".into(),
        )
    } else {
        return Ok(json!({"kind":"not_requested"}));
    };
    Ok(json!({"version":1,"session_id":session_id,"kind":kind,"message":message}))
}

#[cfg(test)]
mod tests;
