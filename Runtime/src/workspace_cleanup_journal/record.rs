//! A cleanup's record as others read it, and as a freeing called off takes it back.

use super::{open_mode, text, CompletedOutcome, Journal, Phase};
use crate::workspace_reconciliation::DatabaseFiles;
use anyhow::{bail, Context, Result};
use rusqlite::{params, Connection, Transaction, TransactionBehavior};
use std::{path::Path, time::Instant};

/// What a caller that wasn't asked by the user (PL13's automatic freeing) adds.
pub struct Consent<'a> {
    /// Judges the fresh admission proof (its preview) before anything is recorded or
    /// removed: a sentence keeps the workspace, so nothing it didn't see is deleted.
    pub admit: &'a dyn Fn(&serde_json::Value) -> Option<String>,
    /// Asked last, right before the first removal is recorded: `false` keeps the
    /// workspace and leaves no record, so its task can go on.
    pub wanted: &'a dyn Fn() -> bool,
}

/// Takes back the request `raw` that this very call recorded, under its caller's locks
/// and only while it's unchanged. Nothing was removed.
pub(super) fn withdraw(
    data: &Path,
    files: &DatabaseFiles,
    key: &str,
    raw: &str,
    deadline: Instant,
) -> Result<()> {
    if !matches!(
        serde_json::from_str::<Journal>(raw)?.phase,
        Phase::Requested
    ) {
        bail!("Cleanup already began; its record stays");
    }
    let conn = open_mode(data, files, deadline, true, false, true)?;
    let tx = Transaction::new_unchecked(&conn, TransactionBehavior::Immediate)?;
    if tx.execute(
        "DELETE FROM metadata WHERE key=?1 AND value=?2",
        params![key, raw],
    )? != 1
    {
        bail!("Cleanup journal changed; its record stays");
    }
    files.validate_connection(&tx)?;
    tx.commit()?;
    Ok(())
}

/// NL1: a freed workspace, its task's record kept (`workspace_discard`): this
/// is written once its folder, registration, ISO entry and branch are gone.
/// Records of earlier versions stay readable below.
const FREED: &str = "workspace_freed:";
#[derive(serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct FreedRecord {
    version: u32,
    /// What was kept and why, when anything was.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    note: Option<String>,
}

/// Records that the workspace is freed; an earlier version's cleanup record
/// and the days' count go with it.
pub fn record_freed(tx: &Transaction, session_id: &str, note: Option<String>) -> Result<()> {
    let record = serde_json::to_string(&FreedRecord { version: 1, note })?;
    tx.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        params![format!("{FREED}{session_id}"), record],
    )?;
    tx.execute(
        "DELETE FROM metadata WHERE key IN (?1,?2)",
        params![
            format!("workspace_cleanup:{session_id}"),
            format!("auto_free_merged:{session_id}")
        ],
    )?;
    Ok(())
}

/// Whether a full-trace cleanup removed this task's workspace and its Git
/// bookkeeping (CL5): only then may its record be deleted for good.
pub fn fully_removed(conn: &Connection, session_id: &str) -> Result<bool> {
    if text(conn, &format!("{FREED}{session_id}"))?.is_some() {
        return Ok(true);
    }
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

/// What a freed task's workspace says of itself.
pub fn freed_message(note: Option<&str>) -> String {
    match note {
        None => {
            "Workspace removed, with its branch and Git registration. Task history is kept.".into()
        }
        Some(note) => format!("Workspace removed. {note} Task history is kept."),
    }
}

/// Historical status only; neither missing paths nor a stored phase authorize
/// deletion or automatic recovery. Corrupt/new records are never overwritten.
pub fn status(conn: &Connection, session_id: &str) -> Result<serde_json::Value> {
    use serde_json::json;
    uuid::Uuid::parse_str(session_id)?;
    if let Some(raw) = text(conn, &format!("{FREED}{session_id}"))? {
        let freed: FreedRecord = serde_json::from_str(&raw).context("Cleanup record unreadable")?;
        return Ok(
            json!({"version":1,"session_id":session_id,"kind":"removed","message":freed_message(freed.note.as_deref()),
            "cleanup_authorized":false,"finishable":false}),
        );
    }
    let unfinished = format!("{}{session_id}", crate::workspace_discard::INTENT);
    if text(conn, &unfinished)?.is_some() {
        return Ok(
            json!({"version":1,"session_id":session_id,"kind":"finishing",
            "message":"Noon is deleting this workspace, and finishes by itself if it is interrupted.",
            "cleanup_authorized":false,"finishable":false}),
        );
    }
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
