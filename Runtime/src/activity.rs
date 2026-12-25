//! Independent bounded observations. Never controls processes, opens files or changes topology.
use anyhow::{bail, Context, Result};
use rusqlite::{params, OptionalExtension, Transaction};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;

pub const RETENTION_COUNT: i64 = 4096;
pub const RETENTION_BYTES: i64 = 8 * 1024 * 1024;
pub const RECORD_BYTES: usize = 4096;
pub const PAGE_BYTES: usize = 32 * 1024;
pub const PAGE_COUNT: usize = 128;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Observation {
    pub session_id: String,
    pub project_id: String,
    pub at: i64,
    pub source: String,
    pub kind: String,
    pub value: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub file_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub actor_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub call_id: Option<String>,
    /// AC2: an `advice` record's text: what Noon told the agent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    /// XP4: on an `outside` record with a file, the imported project and the
    /// checkout holding it; the record's `project_id` stays its task's.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub place: Option<crate::place::PlaceRef>,
}
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Read {
    pub cursor: Option<String>,
    #[serde(default = "default_limit")]
    pub limit: usize,
}
fn default_limit() -> usize {
    PAGE_COUNT
}

pub fn migrate(tx: &Transaction<'_>) -> Result<()> {
    tx.execute_batch("CREATE TABLE activity(seq INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL REFERENCES sessions(id), data TEXT NOT NULL, bytes INTEGER NOT NULL);
        INSERT INTO metadata(key,value) VALUES('activity_dropped_through','0');")?;
    tx.execute(
        "INSERT INTO metadata(key,value) VALUES('activity_stream',?1)",
        [crate::ids::Uuid::new_v4().to_string()],
    )?;
    Ok(())
}
/// The caller owns the session transaction (or a savepoint in one, TP3). State
/// and observation commit together.
pub fn append(tx: &rusqlite::Connection, event: &Observation) -> Result<()> {
    validate(event)?;
    validate_owner(event, &session_owner(tx, &event.session_id)?)?;
    let data = serde_json::to_string(event)?;
    if data.len() > RECORD_BYTES {
        bail!("activity record exceeds byte budget");
    }
    tx.execute(
        "INSERT INTO activity(session_id,data,bytes) VALUES(?1,?2,?3)",
        params![event.session_id, data, data.len() as i64],
    )?;
    // The task's last touch outlives the record (AG-R2).
    crate::presence::observe(tx, tx.last_insert_rowid(), event)?;
    // N10: work in another checkout of the repository, counted.
    crate::outside::observe(tx, event)?;
    let cutoff: Option<i64> = tx.query_row("SELECT max(seq) FROM (SELECT seq, row_number() OVER (ORDER BY seq DESC) AS ordinal, sum(bytes) OVER (ORDER BY seq DESC) AS total FROM activity) WHERE ordinal>?1 OR total>?2", params![RETENTION_COUNT, RETENTION_BYTES], |r| r.get(0))?;
    if let Some(cutoff) = cutoff {
        tx.execute("DELETE FROM activity WHERE seq<=?1", [cutoff])?;
        tx.execute(
            "UPDATE metadata SET value=?1 WHERE key='activity_dropped_through'",
            [cutoff.to_string()],
        )?;
    }
    Ok(())
}
fn session_owner(conn: &rusqlite::Connection, id: &str) -> Result<crate::database::Session> {
    let (project, data): (String, String) = conn.query_row(
        "SELECT project_id,data FROM sessions WHERE id=?1",
        [id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let owner: crate::database::Session = serde_json::from_str(&data)?;
    if owner.id != id || owner.project_id != project {
        bail!("inconsistent activity session owner");
    }
    Ok(owner)
}
fn validate_owner(event: &Observation, owner: &crate::database::Session) -> Result<()> {
    if event.session_id != owner.id || event.project_id != owner.project_id {
        bail!("activity session/project ownership mismatch");
    }
    let integration = match event.source.as_str() {
        "claude_hooks" => Some("claude_hooks"),
        "codex_hooks" => Some("codex_hooks"),
        _ => None,
    };
    if integration.is_some() && integration != owner.integration.as_deref() {
        bail!("activity provider source does not match session integration");
    }
    Ok(())
}
fn validate(event: &Observation) -> Result<()> {
    crate::protocol::nonempty(&event.session_id, "activity session", 128)?;
    crate::protocol::nonempty(&event.project_id, "activity project", 128)?;
    crate::protocol::nonempty(&event.value, "activity value", 128)?;
    let valid = match (event.source.as_str(), event.kind.as_str()) {
        ("runtime", "process_state") => matches!(
            event.value.as_str(),
            "preparing" | "running" | "stopping" | "stopped" | "exited" | "failed" | "interrupted"
        ),
        ("runtime", "session_error") => event.value == "reported",
        ("claude_hooks" | "codex_hooks", "provider_state") => matches!(
            event.value.as_str(),
            "ready" | "working" | "background" | "approval" | "input" | "review" | "error"
        ),
        ("claude_hooks", "turn_failed") => {
            event.value == crate::provider::failure_kind(&event.value)
        }
        ("claude_hooks", "input_requested") => crate::provider::safe_tool(&event.value),
        (
            "claude_hooks" | "codex_hooks",
            "tool_started" | "tool_finished" | "tool_failed" | "approval_requested",
        ) => crate::provider::safe_tool(&event.value),
        ("claude_hooks", "observer_gap") => event.value == "tracking_limit",
        ("codex_hooks", "observer_gap") => matches!(
            event.value.as_str(),
            "tracking_limit" | "correlation_conflict" | "unreadable_event"
        ),
        ("claude_hooks", "attention_notification") => event.value == "permission_prompt",
        // Claude's file tools, and both providers' plainly read shell commands.
        ("claude_hooks", "read" | "search" | "edit") => true,
        // AC3: one of Noon's tools the agent asked (a file for noon_file).
        ("claude_hooks" | "codex_hooks", "asked") => {
            crate::agents::tools::is_tool(&event.value)
                && (event.value == "noon_file" || event.file_id.is_none())
        }
        // AC2: what the hook told the agent, with its text.
        ("claude_hooks" | "codex_hooks", "advice") => {
            matches!(event.value.as_str(), "brief" | "delta" | "note")
                && event.text.as_ref().is_some_and(|t| {
                    !t.is_empty() && t.chars().count() <= crate::provider::ADVICE_CHARS
                })
                && (event.value == "note") == event.file_id.is_some()
        }
        ("codex_hooks", "read" | "search") => true,
        // N10: a read, search or edit in another checkout of the repository;
        // XP4: with the file and its place in an imported project, both agents.
        ("claude_hooks" | "codex_hooks", crate::outside::KIND) => {
            crate::outside::valid(&event.value)
                && event.file_id.is_some() == event.place.is_some()
                && event
                    .place
                    .as_ref()
                    .is_none_or(crate::place::PlaceRef::valid)
        }
        // N11: the agent's terminal started another conversation.
        ("claude_hooks" | "codex_hooks", crate::conversation::KIND) => {
            crate::conversation::conversation_source(Some(&event.value)).is_some()
                && event.file_id.is_none()
        }
        (source @ ("git_status" | "git_trace2"), kind) => {
            crate::git_activity::valid(source, kind, &event.value)
        }
        // Any program's writes in the workspace, for every integration (AM4).
        // SK2c: a removal reaches the code graph's deltas only, never the journal.
        (crate::workspace_watch::SOURCE, kind) => {
            crate::workspace_watch::valid(kind, &event.value)
                && event.value != crate::workspace_watch::REMOVE
                && (kind == "edit") == event.file_id.is_some()
        }
        _ => false,
    };
    if !valid
        || event.at < 0
        || (event.text.is_some() && event.kind != "advice")
        || (event.place.is_some() && event.kind != crate::outside::KIND)
    {
        bail!("invalid activity observation");
    }
    for (field, limit) in [(&event.actor_id, 256), (&event.call_id, 512)] {
        if field
            .as_ref()
            .is_some_and(|id| !crate::provider::safe_id(id, limit))
            || (field.is_some() && !matches!(event.source.as_str(), "claude_hooks" | "codex_hooks"))
        {
            bail!("invalid activity tool correlation");
        }
    }
    if let Some(file) = &event.file_id {
        if !matches!(
            event.kind.as_str(),
            "read" | "search" | "edit" | "file_state" | "advice" | "asked" | crate::outside::KIND
        ) {
            bail!("activity kind cannot own a file");
        }
        if !safe_file_id(file) {
            bail!("activity file identity must be a safe relative path");
        }
    }
    Ok(())
}
pub fn safe_file_id(file: &str) -> bool {
    use base64::Engine;
    if file.len() > 2732 {
        return false;
    }
    let Ok(raw) = base64::engine::general_purpose::STANDARD.decode(file) else {
        return false;
    };
    !raw.is_empty()
        && raw.len() <= 2048
        && !raw.contains(&0)
        && !raw.starts_with(b"/")
        && !raw
            .split(|b| *b == b'/')
            .any(|p| p.is_empty() || p == b"." || p == b"..")
        && base64::engine::general_purpose::STANDARD.encode(&raw) == file
}
fn position(cursor: &str) -> Result<(&str, i64)> {
    if cursor.len() > 80 {
        bail!("invalid activity cursor");
    }
    let (stream, number) = cursor.split_once(':').context("invalid activity cursor")?;
    let id = crate::ids::Uuid::parse_str(stream).context("invalid activity cursor stream")?;
    let seq: i64 = number.parse().context("invalid activity cursor position")?;
    if id.to_string() != stream || seq < 0 || seq.to_string() != number {
        bail!("invalid activity cursor");
    }
    Ok((stream, seq))
}
pub fn read(db: &crate::database::Database, request: Read) -> Result<Value> {
    if request.limit == 0 || request.limit > PAGE_COUNT {
        bail!("activity limit must be 1..128");
    }
    let stream: String = db.0.query_row(
        "SELECT value FROM metadata WHERE key='activity_stream'",
        [],
        |r| r.get(0),
    )?;
    let dropped: i64 =
        db.0.query_row(
            "SELECT value FROM metadata WHERE key='activity_dropped_through'",
            [],
            |r| r.get::<_, String>(0),
        )?
        .parse()?;
    let high: i64 =
        db.0.query_row(
            "SELECT seq FROM sqlite_sequence WHERE name='activity'",
            [],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(0);
    if stream.len() != 36
        || crate::ids::Uuid::parse_str(&stream)
            .map(|id| id.to_string() != stream)
            .unwrap_or(true)
        || dropped < 0
        || high < dropped
    {
        bail!("invalid stored activity cursor metadata; history preserved");
    }
    let requested = request.cursor.as_deref().map(position).transpose()?;
    let reset = requested.is_some_and(|(id, seq)| id != stream || seq > high);
    let gap = !reset && requested.is_some_and(|(_, seq)| seq < dropped);
    let after = if reset || gap {
        dropped
    } else {
        requested.map_or(dropped, |(_, seq)| seq)
    };
    let mut statement = db
        .0
        .prepare("SELECT seq,data,session_id FROM activity WHERE seq>?1 ORDER BY seq LIMIT ?2")?;
    let rows = statement.query_map(params![after, request.limit as i64], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
        ))
    })?;
    let mut events = Vec::new();
    let mut bytes = 2048; // Envelope and RPC headroom.
    let mut next = after;
    let mut owners = HashMap::new();
    for row in rows {
        let (seq, data, session_id) = row?;
        if data.len() > RECORD_BYTES {
            bail!("stored activity record exceeds byte budget; history preserved");
        }
        let observation: Observation = serde_json::from_str(&data)
            .context("invalid stored activity record; history preserved")?;
        validate(&observation)?;
        if observation.session_id != session_id {
            bail!("stored activity owner mismatch; history preserved");
        }
        if let std::collections::hash_map::Entry::Vacant(entry) = owners.entry(session_id.clone()) {
            entry.insert(session_owner(&db.0, &session_id)?);
        }
        validate_owner(&observation, &owners[&session_id])?;
        let mut event = serde_json::to_value(observation)?;
        event["seq"] = json!(seq);
        let cost = serde_json::to_vec(&event)?.len() + 1;
        if bytes + cost > PAGE_BYTES {
            break;
        }
        bytes += cost;
        next = seq;
        events.push(event);
    }
    Ok(
        json!({"schema_version":1,"stream_id":stream,"requested_cursor":request.cursor,
        "next_cursor":format!("{stream}:{next}"),"high_watermark":high,"dropped_through":dropped,
        "gap":gap,"reset":reset,"has_more":next < high,"events":events,
        "retention_count":RETENTION_COUNT,"retention_bytes":RETENTION_BYTES}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::database::{Database, Session};
    use base64::Engine;
    fn fixture() -> (tempfile::TempDir, Database, Session) {
        let dir = tempfile::tempdir().unwrap();
        let db = Database::open(&dir.path().join("state.sqlite3")).unwrap();
        db.0.execute(
            "INSERT INTO projects VALUES('p','fixture','/fixture','/fixture/.git')",
            [],
        )
        .unwrap();
        let session: Session = serde_json::from_value(json!({"id":"s","project_id":"p","title":"fixture","provider":"Claude Code","program":"/bin/sh","args":[],"workspace":"/fixture/workspace","branch":"atlas/s","state":"preparing","created_at":1,"attention":true,"integration":"claude_hooks","agent_state":"connecting"})).unwrap();
        db.save_session(&session).unwrap();
        (dir, db, session)
    }
    fn page(db: &Database, cursor: Option<String>, limit: usize) -> Value {
        read(db, Read { cursor, limit }).unwrap()
    }
    fn observation() -> Observation {
        Observation {
            session_id: "s".into(),
            project_id: "p".into(),
            at: 1,
            source: "claude_hooks".into(),
            kind: "read".into(),
            value: "Read".into(),
            file_id: Some(base64::engine::general_purpose::STANDARD.encode(b"src/a.swift")),
            actor_id: None,
            call_id: None,
            text: None,
            place: None,
        }
    }
    #[test]
    fn malformed_stored_observation_fails_without_panicking_or_changing_session_state() {
        let (_dir, db, _session) = fixture();
        db.0.execute("UPDATE activity SET data=?1", ["\"unexpected scalar\""])
            .unwrap();
        assert!(read(
            &db,
            Read {
                cursor: None,
                limit: 128
            }
        )
        .is_err());
        assert_eq!(db.session("s").unwrap().state, "preparing");
        db.0.execute(
            "UPDATE activity SET data=?1",
            ["x".repeat(RECORD_BYTES + 1)],
        )
        .unwrap();
        assert!(read(
            &db,
            Read {
                cursor: None,
                limit: 128
            }
        )
        .is_err());
        assert_eq!(db.session("s").unwrap().state, "preparing");
    }
    #[test]
    fn corrupt_stream_metadata_cannot_escape_page_bounds_or_fabricate_retention() {
        let (_dir, db, _session) = fixture();
        let stream = page(&db, None, 128)["stream_id"]
            .as_str()
            .unwrap()
            .to_string();
        db.0.execute(
            "UPDATE metadata SET value=?1 WHERE key='activity_stream'",
            ["x".repeat(PAGE_BYTES)],
        )
        .unwrap();
        assert!(read(
            &db,
            Read {
                cursor: None,
                limit: 128
            }
        )
        .is_err());
        db.0.execute(
            "UPDATE metadata SET value=?1 WHERE key='activity_stream'",
            [stream],
        )
        .unwrap();
        for invalid in ["-1", "99999"] {
            db.0.execute(
                "UPDATE metadata SET value=?1 WHERE key='activity_dropped_through'",
                [invalid],
            )
            .unwrap();
            assert!(read(
                &db,
                Read {
                    cursor: None,
                    limit: 128
                }
            )
            .is_err());
        }
        assert_eq!(db.session("s").unwrap().state, "preparing");
    }
    #[test]
    fn workspace_writes_are_valid_for_any_integration_and_nothing_else() {
        let (_dir, db, mut session) = fixture();
        let file = Some(base64::engine::general_purpose::STANDARD.encode(b"README.md"));
        let write = |kind: &str, value: &str, file_id: Option<String>| Observation {
            source: "workspace_watch".into(),
            kind: kind.into(),
            value: value.into(),
            file_id,
            ..observation()
        };
        for integration in [None, Some("claude_hooks"), Some("codex_terminal")] {
            session.integration = integration.map(str::to_owned);
            db.save_session(&session).unwrap();
            let tx = db.0.unchecked_transaction().unwrap();
            append(&tx, &write("edit", "write", file.clone())).unwrap();
            append(&tx, &write("observer_state", "available", None)).unwrap();
            append(&tx, &write("observer_gap", "tracking_limit", None)).unwrap();
            append(&tx, &write("observer_gap", "queue_pressure", None)).unwrap();
            tx.commit().unwrap();
        }
        let tx = db.0.unchecked_transaction().unwrap();
        for bad in [
            write("read", "write", file.clone()),
            write("search", "write", file.clone()),
            write("edit", "read", file.clone()),
            write("edit", "write", None),
            write("observer_state", "available", file.clone()),
            write("observer_gap", "packet_limit", None),
            Observation {
                actor_id: Some("agent".into()),
                ..write("edit", "write", file.clone())
            },
        ] {
            assert!(append(&tx, &bad).is_err(), "{bad:?}");
        }
    }
    #[test]
    fn provider_source_and_stored_payload_must_match_the_owning_session() {
        let (_dir, db, mut session) = fixture();
        session.integration = None;
        db.save_session(&session).unwrap();
        let tx = db.0.unchecked_transaction().unwrap();
        assert!(append(&tx, &observation()).is_err());
        drop(tx);
        let wrong = Observation {
            session_id: "another".into(),
            project_id: "p".into(),
            at: 1,
            source: "runtime".into(),
            kind: "process_state".into(),
            value: "preparing".into(),
            file_id: None,
            actor_id: None,
            call_id: None,
            text: None,
            place: None,
        };
        db.0.execute(
            "UPDATE activity SET data=?1",
            [serde_json::to_string(&wrong).unwrap()],
        )
        .unwrap();
        assert!(read(
            &db,
            Read {
                cursor: None,
                limit: 128
            }
        )
        .is_err());
    }
    #[test]
    fn state_and_observation_are_atomic_and_duplicate_saves_are_quiet() {
        let (_dir, db, mut session) = fixture();
        db.save_session(&session).unwrap();
        assert_eq!(page(&db, None, 128)["events"].as_array().unwrap().len(), 1);
        session.state = "running".into();
        db.save_session(&session).unwrap();
        session.agent_state = Some("approval".into());
        db.save_session(&session).unwrap();
        db.save_session(&session).unwrap();
        let before = page(&db, None, 128);
        assert_eq!(before["events"].as_array().unwrap().len(), 3);
        assert_eq!(before["events"][2]["source"], "claude_hooks");
        session.agent_state = Some("fabricated".into());
        assert!(db.save_session(&session).is_err());
        assert_eq!(
            db.session("s").unwrap().agent_state.as_deref(),
            Some("approval")
        );
        assert_eq!(page(&db, None, 128), before);
        session.agent_state = Some("approval".into());
        session.error = Some("secret terminal detail".into());
        db.save_session(&session).unwrap();
        assert!(!page(&db, None, 128).to_string().contains("secret terminal"));
    }
    #[test]
    fn cursor_restart_recovery_does_not_replay_or_promote_provider_history() {
        let (dir, db, mut session) = fixture();
        session.state = "running".into();
        session.agent_state = Some("working".into());
        db.save_session(&session).unwrap();
        let initial = page(&db, None, 1);
        assert_eq!(initial["has_more"], true);
        let cursor = initial["next_cursor"].as_str().unwrap().to_string();
        let rest = page(&db, Some(cursor), 128);
        let cursor = rest["next_cursor"].as_str().unwrap().to_string();
        assert!(page(&db, Some(cursor.clone()), 128)["events"]
            .as_array()
            .unwrap()
            .is_empty());
        drop(db);
        let db = Database::open(&dir.path().join("state.sqlite3")).unwrap();
        assert_eq!(db.session("s").unwrap().state, "interrupted");
        assert_eq!(db.session("s").unwrap().agent_state, None);
        let recovered = page(&db, Some(cursor), 128);
        assert_eq!(recovered["reset"], false);
        assert_eq!(recovered["gap"], false);
        assert_eq!(recovered["events"][0]["value"], "interrupted");
        let stream = recovered["stream_id"].as_str().unwrap();
        for cursor in [
            format!("{}:0", crate::ids::Uuid::new_v4()),
            format!("{stream}:999999"),
        ] {
            assert_eq!(page(&db, Some(cursor), 128)["reset"], true);
        }
        for cursor in [
            "oops".into(),
            format!("{stream}:-1"),
            format!("{stream}:01"),
            format!("{stream}:999999999999999999999999"),
        ] {
            assert!(read(
                &db,
                Read {
                    cursor: Some(cursor),
                    limit: 128
                }
            )
            .is_err());
        }
        for limit in [0, 129] {
            assert!(read(
                &db,
                Read {
                    cursor: None,
                    limit
                }
            )
            .is_err());
        }
    }
    /// A removed task's records leave holes, which the app's reader goes over
    /// (`ActivityTimeline`); the rest keep their numbers.
    #[test]
    fn a_removed_tasks_records_leave_holes_and_the_rest_keep_their_sequence() {
        let (_dir, db, session) = fixture();
        for id in ["middle", "newest"] {
            let mut other = session.clone();
            other.id = id.into();
            db.save_session(&other).unwrap();
            other.state = "failed".into();
            db.save_session(&other).unwrap();
            append(&db.0, &observation()).unwrap(); // "s", after each of them
        }
        let mut last = observation();
        last.session_id = "newest".into();
        append(&db.0, &last).unwrap();
        let seqs = |page: &Value| -> Vec<i64> {
            let events = page["events"].as_array().unwrap();
            events.iter().map(|e| e["seq"].as_i64().unwrap()).collect()
        };
        assert_eq!(seqs(&page(&db, None, 128)), [1, 2, 3, 4, 5, 6, 7, 8]);
        db.delete_session("middle").unwrap();
        assert_eq!(seqs(&page(&db, None, 128)), [1, 4, 5, 6, 7, 8]);
        db.delete_session("newest").unwrap();
        let rest = page(&db, None, 128);
        assert_eq!(seqs(&rest), [1, 4, 7]);
        assert!(rest["has_more"].as_bool().unwrap() && !rest["gap"].as_bool().unwrap());
        let cursor = rest["next_cursor"].as_str().unwrap().to_owned();
        let end = page(&db, Some(cursor.clone()), 128);
        assert!(seqs(&end).is_empty() && end["has_more"].as_bool().unwrap());
        assert_eq!(end["next_cursor"], cursor.as_str());
        append(&db.0, &observation()).unwrap();
        assert_eq!(seqs(&page(&db, Some(cursor), 128)), [9]);
    }
    #[test]
    fn retention_and_page_count_and_bytes_are_bounded_with_explicit_gaps() {
        let (_dir, db, _session) = fixture();
        let initial = page(&db, None, 128);
        let cursor = initial["next_cursor"].as_str().unwrap().to_string();
        let event = observation();
        let data = serde_json::to_string(&event).unwrap();
        let tx = db.0.unchecked_transaction().unwrap();
        // Seed over-budget history without a slow per-row prune, then exercise the actual append.
        for _ in 0..4200 {
            tx.execute(
                "INSERT INTO activity(session_id,data,bytes) VALUES('s',?1,?2)",
                params![data, data.len() as i64],
            )
            .unwrap();
        }
        append(&tx, &event).unwrap();
        tx.commit().unwrap();
        let retained: i64 =
            db.0.query_row("SELECT count(*) FROM activity", [], |r| r.get(0))
                .unwrap();
        assert_eq!(retained, RETENTION_COUNT);
        let gap = page(&db, Some(cursor), 128);
        assert_eq!(gap["gap"], true);
        assert_eq!(gap["reset"], false);
        assert!(gap["events"].as_array().unwrap().len() <= PAGE_COUNT);
        assert!(serde_json::to_vec(&gap).unwrap().len() <= PAGE_BYTES);
        let mut wide = observation();
        wide.file_id = Some(base64::engine::general_purpose::STANDARD.encode(vec![b'x'; 2048]));
        let data = serde_json::to_string(&wide).unwrap();
        let tx = db.0.unchecked_transaction().unwrap();
        for _ in 0..3000 {
            tx.execute(
                "INSERT INTO activity(session_id,data,bytes) VALUES('s',?1,?2)",
                params![data, data.len() as i64],
            )
            .unwrap();
        }
        append(&tx, &wide).unwrap();
        tx.commit().unwrap();
        let total: i64 =
            db.0.query_row("SELECT sum(bytes) FROM activity", [], |r| r.get(0))
                .unwrap();
        assert!(total <= RETENTION_BYTES);
        let wide = page(&db, None, 128);
        assert!(wide["events"].as_array().unwrap().len() < PAGE_COUNT);
        assert!(serde_json::to_vec(&wide).unwrap().len() <= PAGE_BYTES);
    }
    #[test]
    fn adapter_contract_rejects_wrong_ownership_and_unsafe_paths_without_opening_files() {
        let (_dir, db, _session) = fixture();
        let tx = db.0.unchecked_transaction().unwrap();
        let mut event = observation();
        event.project_id = "other".into();
        assert!(append(&tx, &event).is_err());
        event.project_id = "p".into();
        for raw in [
            b"/outside".as_slice(),
            b"a/../b",
            b"a//b",
            b"./a",
            b"a/",
            b"a\0b",
            b"",
        ] {
            event.file_id = Some(base64::engine::general_purpose::STANDARD.encode(raw));
            assert!(append(&tx, &event).is_err());
        }
        event.file_id = Some(base64::engine::general_purpose::STANDARD.encode(b"weird\xff/file"));
        append(&tx, &event).unwrap();
        // Rollback includes retention/cursor state, too.
        drop(tx);
        assert_eq!(page(&db, None, 128)["events"].as_array().unwrap().len(), 1);
    }

    /// XP4: an `outside` record names a file exactly when it names a place,
    /// from either agent; a place on any other kind is refused.
    #[test]
    fn outside_records_carry_a_file_exactly_with_a_place() {
        let place = crate::place::PlaceRef {
            project: "other".into(),
            checkout: crate::place::Checkout::Other,
        };
        for source in ["claude_hooks", "codex_hooks"] {
            let mut event = observation();
            event.source = source.into();
            event.kind = "outside".into();
            event.value = "edit".into();
            event.place = Some(place.clone());
            assert!(validate(&event).is_ok(), "{source}");
            let mut fileless = event.clone();
            fileless.file_id = None;
            assert!(validate(&fileless).is_err());
            fileless.place = None;
            assert!(validate(&fileless).is_ok());
            let mut placeless = event.clone();
            placeless.place = None;
            assert!(validate(&placeless).is_err());
            let mut bad = event.clone();
            bad.place = Some(crate::place::PlaceRef {
                project: String::new(),
                checkout: crate::place::Checkout::Folder,
            });
            assert!(validate(&bad).is_err());
        }
        let mut read = observation();
        read.place = Some(place);
        assert!(validate(&read).is_err());
    }
}
