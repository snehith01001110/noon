//! Advisory, read-only recovery inspection. Never acquires a writable lock or
//! manufactures historical ownership from the current occupant of a path.
use crate::{
    database::Session,
    repository_identity::{Repository, Worktree},
    review::GitReader,
};
use anyhow::{bail, Context, Result};
use iso_code::restricted::{DirectoryIdentity, OwnerIntent, OwnerRecord, OWNER_KEY};
use rusqlite::{Connection, OptionalExtension};
use serde_json::{json, Value};
use std::{
    fs,
    path::Path,
    time::{Duration, Instant},
};

pub fn binding(conn: &Connection, id: &str) -> Result<Option<Worktree>> {
    let key = format!("worktree_identity:{id}");
    let length: Option<i64> = conn
        .query_row(
            "SELECT length(CAST(value AS BLOB)) FROM metadata WHERE key=?1",
            [&key],
            |r| r.get(0),
        )
        .optional()?;
    let Some(length) = length else {
        return Ok(None);
    };
    if !(0..=16 * 1024).contains(&length) {
        bail!("Historical workspace identity exceeds its limit; retained");
    }
    let text: String = conn.query_row("SELECT value FROM metadata WHERE key=?1", [&key], |r| {
        r.get(0)
    })?;
    Ok(Some(crate::repository_identity::decode(&text)?))
}

fn report(session: &Session, kind: &str, reason: &str, message: &str) -> Value {
    json!({"version":1,"session_id":session.id,"kind":kind,"reason":reason,
        "message":message.chars().take(2048).collect::<String>(),
        "base_commit":session.base_commit,"filesystem_identity_verified":false,
        "owned":false,"mutation_performed":false,"observed_at":crate::protocol::now()})
}

pub fn inspect(
    session: Session,
    repository: Result<Repository>,
    historical: Result<Option<Worktree>>,
    data: &Path,
) -> Result<Value> {
    let deadline = Instant::now() + Duration::from_secs(10);
    let result: Result<Value> = (|| {
        if session.state == "preparing" {
            return Ok(report(
                &session,
                "preparing",
                "workspace_preparing",
                "Workspace preparation is still in progress; no recovery action was taken.",
            ));
        }
        let repository = repository.context("Historical project identity is unavailable")?;
        repository.validate_until(deadline)?;
        let historical = historical.context("Historical workspace identity is unavailable")?;
        if let Some(binding) = &historical {
            binding.validate_metadata()?;
            if !binding.agrees(
                Path::new(&session.workspace),
                &format!("refs/heads/{}", session.branch),
            ) {
                return Ok(report(&session,"conflict","worktree_binding_conflict","Historical workspace identity contradicts the session; files and records retained."));
            }
        }
        let intent = OwnerIntent::capture(
            &session.id,
            &session.project_id,
            data,
            repository.root(),
            repository.common(),
        )?;
        if intent.path != Path::new(&session.workspace) || intent.branch != session.branch {
            return Ok(report(
                &session,
                "conflict",
                "session_path_conflict",
                "Session path or branch is outside its exact private workspace; retained.",
            ));
        }
        let Some(entry) = iso_code::restricted::retained_entry(&intent)? else {
            return Ok(report(
                &session,
                "unavailable",
                "iso_metadata_missing",
                "Workspace metadata is missing; no directory or record was created.",
            ));
        };
        if entry.path != session.workspace
            || entry.branch != session.branch
            || session
                .base_commit
                .as_ref()
                .is_some_and(|base| *base != entry.base_commit)
        {
            return Ok(report(
                &session,
                "conflict",
                "session_metadata_conflict",
                "Session and retained creation metadata disagree; files and records retained.",
            ));
        }
        let owner: Option<OwnerRecord> = entry
            .extra
            .get(OWNER_KEY)
            .map(|v| serde_json::from_value(v.clone()))
            .transpose()?;
        if let Some(owner) = &owner {
            owner.intent.validate()?;
            if owner.intent.session_id != intent.session_id
                || owner.intent.project_id != intent.project_id
                || owner.intent.data.path != intent.data.path
                || owner.intent.root.path != intent.root.path
                || owner.intent.common.path != intent.common.path
                || owner.intent.path != intent.path
                || owner.intent.branch != intent.branch
                || owner.base_commit != entry.base_commit
            {
                return Ok(report(
                    &session,
                    "conflict",
                    "owner_conflict",
                    "Workspace belongs to a different retained owner; no adoption was performed.",
                ));
            }
        }
        let reader = GitReader::until(repository.root(), deadline)?;
        if reader.text(&["cat-file", "-t", &entry.base_commit])? != "commit" {
            bail!("Retained creation baseline is not a commit; no moving HEAD was used");
        }
        let records = reader.bytes(&["worktree", "list", "--porcelain", "-z"])?;
        let path_field = format!("worktree {}", session.workspace);
        let branch_field = format!("branch refs/heads/{}", session.branch);
        let fields: Vec<_> = records.split(|b| *b == 0).collect();
        let matches: Vec<_> = fields
            .split(|field| field.is_empty())
            .filter(|record| record.contains(&path_field.as_bytes()))
            .collect();
        if matches.len() > 1
            || matches
                .iter()
                .any(|record| !record.contains(&branch_field.as_bytes()))
        {
            return Ok(report(
                &session,
                "conflict",
                "git_registration_conflict",
                "Git registers this path to a different or ambiguous branch; retained.",
            ));
        }
        let missing = match fs::symlink_metadata(&intent.path) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => true,
            Err(error) => return Err(error.into()),
            Ok(_) => {
                DirectoryIdentity::capture(&intent.path)?;
                false
            }
        };
        if matches.is_empty() || missing {
            let creating =
                owner.is_some() && entry.state == iso_code::types::WorktreeState::Creating;
            return Ok(report(&session,if creating {"incomplete"} else {"unavailable"},"materialization_incomplete","The checkout or exact Git registration is missing. Partial files and creation intent remain untouched."));
        }
        if !matches[0]
            .iter()
            .any(|field| *field == b"locked" || field.starts_with(b"locked "))
        {
            return Ok(report(
                &session,
                "conflict",
                "git_unlocked",
                "Git no longer locks this workspace; it was not relocked or adopted.",
            ));
        }
        // Bound workspaces always use their original proof. A fresh capture is
        // only a legacy diagnostic and never substitutes for retained history.
        if let Some(binding) = &historical {
            binding.validate_locked_until(&repository, deadline)?;
        } else {
            let current = Worktree::capture_until(
                &repository,
                &intent.path,
                &branch_field["branch ".len()..],
                deadline,
            )?;
            current.validate_locked_until(&repository, deadline)?;
        }
        let (kind, reason, message) = if owner.is_none() {
            ("legacy","owner_missing","Older workspace has no Noon owner proof; explicit adoption is required. History is retained.")
        } else if entry.state == iso_code::types::WorktreeState::Creating {
            let workspace = GitReader::until(&intent.path, deadline)?;
            if workspace.text(&["rev-parse", "--verify", "HEAD^{commit}"])? != entry.base_commit {
                return Ok(report(
                    &session,
                    "conflict",
                    "creating_head_changed",
                    "Materialized creation no longer matches its exact starting commit; retained.",
                ));
            }
            ("materialized","creation_unfinished","The locked checkout matches retained Creating intent; explicit reconciliation is required. No state was changed.")
        } else if entry.state != iso_code::types::WorktreeState::Locked {
            (
                "conflict",
                "iso_lifecycle_conflict",
                "Retained lifecycle is not a locked Noon workspace; records and files retained.",
            )
        } else if historical.is_none() {
            ("legacy","worktree_binding_missing","Historical workspace directory proof is missing; explicit reconciliation is required. No current identity was saved.")
        } else if session.base_commit.is_none() {
            ("materialized","baseline_unpersisted","Creation metadata retains the exact baseline, but the session has not saved it; explicit reconciliation is required.")
        } else {
            ("retained","verified","Session, owner, locked Git registration and historical directory identities agree. This report does not authorize cleanup.")
        };
        // Complete all Git diagnostics before the final original-identity and
        // metadata checks. The report remains advisory rather than a reservation.
        repository.validate_until(deadline)?;
        if let Some(binding) = &historical {
            binding.validate_locked_until(&repository, deadline)?;
        }
        intent.validate()?;
        if iso_code::restricted::retained_entry(&intent)?
            .as_ref()
            .map(serde_json::to_value)
            .transpose()?
            != Some(serde_json::to_value(&entry)?)
        {
            return Ok(report(&session,"unavailable","evidence_changed","Retained workspace metadata changed during inspection; refresh for a new advisory report."));
        }
        repository.validate_directories()?;
        if let Some(binding) = &historical {
            binding.validate_directories()?;
        }
        let mut value = report(&session, kind, reason, message);
        value["owned"] = json!(owner.is_some());
        value["filesystem_identity_verified"] = json!(historical.is_some());
        value["creation_base_commit"] = json!(entry.base_commit);
        Ok(value)
    })();
    let value = match result {
        Ok(value) => value,
        Err(error) => report(
            &session,
            "unavailable",
            "evidence_unavailable",
            &format!("{error:#}. Files and records retained; no recovery action was taken."),
        ),
    };
    crate::protocol::bounded(value, 32 * 1024)
}
