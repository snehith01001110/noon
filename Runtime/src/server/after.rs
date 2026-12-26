//! PA5: a task that starts after another is merged.
//! The research's one cheap intervention that recovered most of the loss is
//! order: a second agent starting from the first one's finished files.
//!
//! A waiting task is a `metadata` row `start_after:<id>` holding the whole
//! `session.start` request it will make, the task it waits for (`after`),
//! when it was made and its state (`waiting`, `starting`). When a merge Noon
//! makes ends (`Message::Merged`, a recovered merge at startup included), or
//! (OG1) a merge made outside Noon is seen in the branch (`server::landed`),
//! every waiting task whose awaited task has a completed merge starts through
//! the ordinary `session.start`, in creation order, on the branch as it is
//! then. `session.start` is idempotent for one id, so a runtime that stops
//! between "starting" and the task existing starts it once, at the next
//! merge's end or by `session.after.start`. Nothing starts by surprise: an
//! awaited task stopped, archived or cleaned up without a merge leaves the
//! waiting task waiting, and the snapshot says why.

use super::Server;
use crate::protocol::Request;
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};

const KEY: &str = "start_after:";

impl Server {
    /// `session.after.create` (`start`: a `session.start` request; `after`:
    /// the task to wait for), `session.after.start` (`id`: start it now),
    /// `session.after.cancel` (`id`).
    pub(super) fn after_request(&mut self, request: &Request) -> Result<Value> {
        let params = &request.params;
        match request.method.as_str() {
            "session.after.create" => {
                let start = params["start"].clone();
                let id = crate::ids::Uuid::parse_str(
                    start["id"].as_str().context("start.id is required")?,
                )?
                .to_string();
                let project = start["project_id"]
                    .as_str()
                    .context("start.project_id is required")?;
                self.db.require_visible_project(project)?;
                if start["title"].as_str().is_none_or(|t| t.trim().is_empty()) {
                    bail!("A task needs an instruction");
                }
                let wanted: super::start::Start = serde_json::from_value(start.clone())?;
                wanted.check()?;
                let after = params["after"].as_str().context("after is required")?;
                let awaited = self
                    .db
                    .session(after)
                    .context("the task to wait for doesn't exist")?;
                if awaited.project_id != project {
                    bail!("A task can wait only for a task of its own project");
                }
                if self.db.has_session(&id)? {
                    bail!("session id already belongs to a task");
                }
                self.attachments_arrived(&id, &wanted.attachments)?;
                // PA5 review: only a merge after this one counts (a task merged
                // once and still working isn't "merged" for a new waiter); an
                // awaited task already ended and merged lets it start at once.
                let latest = self.latest_merge(after)?;
                let since = match latest {
                    Some(at) if !crate::agents::facts::is_live(&awaited) => at - 1,
                    Some(at) => at,
                    None => 0,
                };
                let record = json!({"id": id, "after": after, "start": start, "since": since,
                                    "created_at": crate::protocol::now(), "state": "waiting"});
                if let Some(existing) = self.after_record(&id)? {
                    if existing["after"] != record["after"] || existing["start"] != record["start"]
                    {
                        bail!("This waiting task already waits with another launch");
                    }
                    return Ok(existing);
                }
                self.save_after(&id, &record)?;
                // Merged already: it starts now.
                self.start_waiting();
                Ok(self.after_record(&id)?.unwrap_or(record))
            }
            "session.after.start" => {
                let id = params["id"].as_str().context("id is required")?;
                let Some(record) = self.after_record(id)? else {
                    bail!("No task waits with that id");
                };
                self.start_or_keep(id, record)
            }
            "session.after.cancel" => {
                let id =
                    crate::ids::Uuid::parse_str(params["id"].as_str().context("id is required")?)?
                        .to_string();
                self.db
                    .0
                    .execute("DELETE FROM metadata WHERE key=?1", [format!("{KEY}{id}")])?;
                self.forget_attachments(&id)?;
                Ok(json!({"cancelled": id}))
            }
            other => bail!("unknown method {other}"),
        }
    }

    /// A merge's thread ended (`Message::Merged`): the merge slot is free, and
    /// any waiting task whose awaited task is now merged starts.
    pub(super) fn merged(&mut self) {
        self.merging = false;
        self.start_waiting();
    }

    /// The waiting tasks for the snapshot, oldest first, each with why it
    /// still waits when its awaited task ended without a merge.
    pub(super) fn waiting_list(&self) -> Result<Value> {
        let mut out = Vec::new();
        for (_, mut record) in self.after_records()? {
            let after = record["after"].as_str().unwrap_or_default().to_owned();
            let reason = match self.db.session(&after) {
                Err(_) => Some("The task it waits for was removed. Start it now or cancel it."),
                Ok(s) if s.archived && !self.merged_task(&after, 0)? => {
                    Some("The task it waits for was archived without being merged. Start it now or cancel it.")
                }
                Ok(s) if !crate::agents::facts::is_live(&s) && !self.merged_task(&after, 0)? => {
                    Some("The task it waits for ended without being merged. Merge it, or start this one now.")
                }
                _ => None,
            };
            record["reason"] = json!(reason);
            out.push(record);
        }
        Ok(json!(out))
    }

    /// Starts each waiting task whose awaited task has a completed merge, in
    /// creation order; a failure is kept on its record, for the person.
    pub(super) fn start_waiting(&mut self) {
        let records = match self.after_records() {
            Ok(records) => records,
            Err(error) => {
                diag!("waiting tasks: {error:#}");
                return;
            }
        };
        for (id, record) in records {
            let after = record["after"].as_str().unwrap_or_default().to_owned();
            let since = record["since"].as_i64().unwrap_or(0);
            // One left `starting` (a stop mid-start) starts again: session.start
            // is idempotent for its id.
            let due =
                record["state"] == "starting" || self.merged_task(&after, since).unwrap_or(false);
            if due {
                let _ = self.start_or_keep(&id, record);
            }
        }
    }

    /// PA5 review: starts one waiting task; a failure keeps it waiting, with
    /// the error, for the person (never left `starting`).
    fn start_or_keep(&mut self, id: &str, record: Value) -> Result<Value> {
        let started = self.start_after(id, record.clone());
        if let Err(error) = &started {
            diag!("waiting task {id}: {error:#}");
            let mut failed = record;
            failed["state"] = json!("waiting");
            failed["error"] = json!(format!("{error:#}"));
            let _ = self.save_after(id, &failed);
        }
        started
    }

    /// At startup (PA5 review): a merge that completed just before a stop, or
    /// a start a stop interrupted, isn't left waiting for another merge.
    pub(super) fn start_waiting_at_startup(&mut self) {
        self.start_waiting();
    }

    /// Starts one waiting task: marked `starting` first (durable), then the
    /// ordinary start, then the record is gone.
    fn start_after(&mut self, id: &str, mut record: Value) -> Result<Value> {
        record["state"] = json!("starting");
        self.save_after(id, &record)?;
        let started = self.start(record["start"].clone())?;
        self.db
            .0
            .execute("DELETE FROM metadata WHERE key=?1", [format!("{KEY}{id}")])?;
        Ok(started)
    }

    /// Whether `session` has a completed merge after `since`: Noon's, or (OG1) one
    /// made outside Noon and seen in the branch.
    fn merged_task(&self, session: &str, since: i64) -> Result<bool> {
        Ok(self.db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM integrations WHERE session_id=?1 AND state='completed' AND updated_at>?2)",
            rusqlite::params![session, since],
            |r| r.get(0),
        )?)
    }

    /// When `session`'s newest completed merge ended, if it has one.
    fn latest_merge(&self, session: &str) -> Result<Option<i64>> {
        Ok(self.db.0.query_row(
            "SELECT max(updated_at) FROM integrations WHERE session_id=?1 AND state='completed'",
            [session],
            |r| r.get(0),
        )?)
    }

    fn after_record(&self, id: &str) -> Result<Option<Value>> {
        use rusqlite::OptionalExtension;
        let value: Option<String> = self
            .db
            .0
            .query_row(
                "SELECT value FROM metadata WHERE key=?1",
                [format!("{KEY}{id}")],
                |r| r.get(0),
            )
            .optional()?;
        Ok(value.and_then(|v| serde_json::from_str(&v).ok()))
    }

    /// Every waiting task, oldest first.
    pub(super) fn after_records(&self) -> Result<Vec<(String, Value)>> {
        let mut statement = self
            .db
            .0
            .prepare("SELECT key, value FROM metadata WHERE key LIKE 'start_after:%'")?;
        let mut records: Vec<(String, Value)> = statement
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
            .filter_map(|row| row.ok())
            .filter_map(|(key, value)| {
                Some((
                    key.strip_prefix(KEY)?.to_owned(),
                    serde_json::from_str(&value).ok()?,
                ))
            })
            .collect();
        records.sort_by_key(|(_, r)| r["created_at"].as_i64().unwrap_or(0));
        Ok(records)
    }

    fn save_after(&self, id: &str, record: &Value) -> Result<()> {
        self.db.0.execute(
            "INSERT INTO metadata(key,value) VALUES(?1,?2)
             ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            rusqlite::params![format!("{KEY}{id}"), record.to_string()],
        )?;
        Ok(())
    }
}
