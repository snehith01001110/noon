//! PL13: the scheduler for freeing merged workspaces (`crate::auto_free` has the
//! rules). One finished workspace looked at a minute, never in the runtime's first
//! five minutes, never while anything starts, merges, cleans, writes or operates on a
//! repository; the look is Workspace Cleanup's own preview (read only). With the
//! user's setting on and every rule met, the workspace goes through the cleanup's own
//! commit, which proves everything again and applies rule 3 to its fresh proof.

use super::*;
use crate::auto_free::{self, Freed, Seen};
use std::collections::{HashMap, HashSet};

/// The scheduler's state on the control loop.
pub(super) struct AutoFree {
    started: Instant,
    last_look: Option<Instant>,
    cursor: usize,
    /// What the last look at each finished workspace found.
    seen: HashMap<String, Seen>,
    /// Workspaces with a file open and unsaved in Noon (the app says which).
    unsaved: HashSet<String>,
    /// The workspace being looked at or freed, and its reconciliation key.
    running: Option<(String, u64)>,
}
impl Default for AutoFree {
    fn default() -> Self {
        Self {
            started: Instant::now(),
            last_look: None,
            cursor: 0,
            seen: HashMap::new(),
            unsaved: HashSet::new(),
            running: None,
        }
    }
}

/// What a look found, from its worker.
pub(super) struct Looked {
    session: Session,
    seen: Seen,
    freed: Option<Freed>,
    error: Option<String>,
}

fn metadata(db: &crate::database::Database, key: &str) -> Result<Option<String>> {
    Ok(db
        .0
        .query_row("SELECT value FROM metadata WHERE key=?1", [key], |r| {
            r.get(0)
        })
        .optional()?)
}
fn set_metadata(db: &crate::database::Database, key: &str, value: &str) -> Result<()> {
    db.0.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        [key, value],
    )?;
    Ok(())
}

fn millis(name: &str, default: u64) -> Duration {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var(name).ok().and_then(|v| v.parse::<u64>().ok()) {
        return Duration::from_millis(ms);
    }
    let _ = name;
    Duration::from_millis(default)
}

impl Server {
    /// The user's setting: None until chosen, Some(0) never, else days.
    fn auto_free_days(&self) -> Option<i64> {
        metadata(&self.db, "auto_free_days")
            .ok()
            .flatten()
            .and_then(|v| v.parse::<i64>().ok())
    }

    /// `workspace.auto_free.get`, `.set {days}` and `.unsaved {sessions}`.
    pub(super) fn auto_free_request(&mut self, request: &Request) -> Result<Value> {
        match request.method.as_str() {
            "workspace.auto_free.set" => {
                let days = request.params["days"]
                    .as_i64()
                    .context("days must be 0, 1, 3 or 7")?;
                if ![0, 1, 3, 7].contains(&days) {
                    bail!("days must be 0 (never), 1, 3 or 7");
                }
                set_metadata(&self.db, "auto_free_days", &days.to_string())?;
            }
            "workspace.auto_free.unsaved" => {
                let sessions = request.params["sessions"]
                    .as_array()
                    .context("sessions must be a list")?;
                self.auto_free.unsaved = sessions
                    .iter()
                    .filter_map(|s| s.as_str().map(str::to_owned))
                    .collect();
            }
            _ => {}
        }
        let now = auto_free::now();
        let freed: Vec<Freed> = self
            .freed_list()?
            .into_iter()
            .filter(|f| now - f.at < auto_free::FREED_DAYS * auto_free::DAY_MS)
            .collect();
        let live: HashSet<String> = self
            .db
            .sessions()?
            .into_iter()
            .filter(|s| !s.archived)
            .map(|s| s.id)
            .collect();
        let seen: Vec<(&String, &Seen)> = self
            .auto_free
            .seen
            .iter()
            .filter(|(id, _)| live.contains(*id))
            .collect();
        Ok(json!({
            "days": self.auto_free_days(),
            "finished_bytes": seen.iter().filter_map(|(_, s)| s.bytes).sum::<u64>(),
            "finished": seen.len(),
            "can_free": seen.iter().filter(|(_, s)| s.can_free).count(),
            "kept": seen.iter().filter_map(|(id, s)| s.kept.as_ref().map(|k| json!({"session_id": id, "reason": k}))).collect::<Vec<_>>(),
            "freed": freed,
        }))
    }

    fn freed_list(&self) -> Result<Vec<Freed>> {
        Ok(metadata(&self.db, "auto_freed")?
            .and_then(|raw| serde_json::from_str::<Vec<Freed>>(&raw).ok())
            .unwrap_or_default())
    }

    /// Called on every turn of the control loop; does something at most once a minute.
    pub(super) fn auto_free_tick(&mut self) -> Result<()> {
        if self.auto_free.running.is_some()
            || self.auto_free.started.elapsed()
                < millis("ATLAS_TEST_AUTO_FREE_START_MS", 5 * 60 * 1000)
        {
            return Ok(());
        }
        if self
            .auto_free
            .last_look
            .is_some_and(|at| at.elapsed() < millis("ATLAS_TEST_AUTO_FREE_EVERY_MS", 60 * 1000))
        {
            return Ok(());
        }
        // Never beside anything starting, merging, cleaning, writing or operating.
        let sessions = self.db.sessions()?;
        if self.merging
            || !self.reconciling.is_empty()
            || !self.git_writes.is_empty()
            || !self.file_writes.is_empty()
            || self
                .repository_operations
                .values()
                .any(|o| o.thread.is_some())
            || sessions
                .iter()
                .any(|s| matches!(s.state.as_str(), "preparing" | "stopping"))
        {
            return Ok(());
        }
        let mut candidates: Vec<&Session> = sessions
            .iter()
            .filter(|s| {
                matches!(
                    s.state.as_str(),
                    "stopped" | "exited" | "failed" | "interrupted"
                ) && !s.archived
                    && s.base_commit.is_some()
                    && !self.runners.contains_key(&s.id)
                    && Path::new(&s.workspace).is_dir()
                    && crate::workspace_cleanup_journal::status(&self.db.0, &s.id)
                        .is_ok_and(|c| c["kind"] == "not_requested")
            })
            .collect();
        self.auto_free.last_look = Some(Instant::now());
        if candidates.is_empty() {
            return Ok(());
        }
        candidates.sort_by(|a, b| a.id.cmp(&b.id));
        let session = candidates[self.auto_free.cursor % candidates.len()].clone();
        self.auto_free.cursor = self.auto_free.cursor.wrapping_add(1);
        let Ok(files) = self.reconciliation_database.clone() else {
            return Ok(());
        };
        let repository = crate::repository_identity::load_record(&self.db.0, &session.project_id)?;
        // Merged by a merge Noon made, else first seen merged by a look.
        let merged_at: Option<i64> = self.db.0.query_row(
            "SELECT MIN(updated_at) FROM integrations WHERE session_id=?1 AND state='completed'",
            [&session.id],
            |r| r.get(0),
        )?;
        let seen_since = metadata(&self.db, &format!("auto_free_merged:{}", session.id))?
            .and_then(|v| v.parse::<i64>().ok());
        let merged_since = match (merged_at, seen_since) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        };
        let free = self
            .auto_free_days()
            .filter(|days| *days > 0)
            .filter(|days| auto_free::old_enough(&session, merged_since, *days, auto_free::now()))
            .is_some()
            && !self.auto_free.unsaved.contains(&session.id);
        let key = u64::MAX - self.next_inspection;
        self.reconciling.insert(key, session.id.clone());
        self.auto_free.running = Some((session.id.clone(), key));
        let data = self.dir.clone();
        let tx = self.tx.clone();
        std::thread::Builder::new()
            .name("atlas-auto-free".into())
            .spawn(move || {
                let looked = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    look(
                        session.clone(),
                        repository,
                        &data,
                        files,
                        merged_since,
                        free,
                    )
                }))
                .unwrap_or_else(|_| Looked {
                    session,
                    seen: Seen::default(),
                    freed: None,
                    error: Some("The look ended unexpectedly".into()),
                });
                let _ = tx.send(Message::AutoFree(Box::new(looked)));
            })?;
        Ok(())
    }

    /// A look's result: remembered for the totals; a freed workspace listed.
    pub(super) fn auto_free_done(&mut self, looked: Looked) -> Result<()> {
        if let Some((_, key)) = self.auto_free.running.take() {
            self.reconciling.remove(&key);
        }
        let id = looked.session.id.clone();
        if let Some(error) = looked.error {
            diag!("automatic freeing of {id}: {error}");
        }
        if let Some(since) = looked.seen.merged_since {
            set_metadata(
                &self.db,
                &format!("auto_free_merged:{id}"),
                &since.to_string(),
            )?;
        }
        if let Some(freed) = looked.freed {
            let now = auto_free::now();
            let mut list: Vec<Freed> = self
                .freed_list()?
                .into_iter()
                .filter(|f| now - f.at < auto_free::FREED_DAYS * auto_free::DAY_MS)
                .collect();
            list.push(freed);
            set_metadata(&self.db, "auto_freed", &serde_json::to_string(&list)?)?;
            self.auto_free.seen.remove(&id);
        } else {
            self.auto_free.seen.insert(id, looked.seen);
        }
        Ok(())
    }
}

/// The worker: Workspace Cleanup's preview; with `free`, its commit with rule 3 on
/// the commit's own fresh proof.
fn look(
    session: Session,
    repository: crate::repository_identity::Repository,
    data: &Path,
    files: crate::workspace_reconciliation::DatabaseFiles,
    merged_since: Option<i64>,
    free: bool,
) -> Looked {
    let workspace = PathBuf::from(&session.workspace);
    let brought = auto_free::brought(data, &session.id);
    let mut seen = Seen {
        at: auto_free::now(),
        merged_since,
        ..Default::default()
    };
    let preview = match crate::workspace_cleanup_preview::preview(
        session.clone(),
        repository.clone(),
        data,
        files.clone(),
        None,
    ) {
        Ok(preview) => preview,
        Err(error) => {
            return Looked {
                session,
                seen,
                freed: None,
                error: Some(error.to_string()),
            }
        }
    };
    seen.bytes = preview["workspace_bytes"].as_u64();
    if preview["eligible"] != true {
        seen.kept = preview["message"].as_str().map(str::to_owned);
        return Looked {
            session,
            seen,
            freed: None,
            error: None,
        };
    }
    seen.merged_since = seen.merged_since.or(Some(auto_free::now()));
    if let Some(kept) = auto_free::judge_ignored(&preview, &workspace, &brought) {
        seen.kept = Some(kept);
        return Looked {
            session,
            seen,
            freed: None,
            error: None,
        };
    }
    seen.can_free = true;
    if !free {
        return Looked {
            session,
            seen,
            freed: None,
            error: None,
        };
    }
    let text = |key: &str| preview[key].as_str().unwrap_or_default().to_owned();
    let request = crate::workspace_cleanup_journal::Request {
        version: 2,
        request_id: uuid::Uuid::new_v4().to_string(),
        confirmed: true,
        session_id: session.id.clone(),
        workspace: session.workspace.clone(),
        branch: session.branch.clone(),
        base_commit: text("base_commit"),
        expected_head: text("workspace_head"),
        target_ref: text("target_ref"),
        expected_target: text("target_commit"),
    };
    let admit = |fresh: &Value| auto_free::judge_ignored(fresh, &workspace, &brought);
    match crate::workspace_cleanup_journal::commit_with(
        session.clone(),
        repository,
        data,
        files,
        request,
        true,
        &admit,
    ) {
        Ok(result) if matches!(result["kind"].as_str(), Some("removed" | "completed")) => {
            let freed = Freed {
                session_id: session.id.clone(),
                title: session
                    .title
                    .lines()
                    .next()
                    .unwrap_or_default()
                    .chars()
                    .take(120)
                    .collect(),
                project_id: session.project_id.clone(),
                bytes: seen.bytes,
                at: auto_free::now(),
            };
            Looked {
                session,
                seen,
                freed: Some(freed),
                error: None,
            }
        }
        Ok(result) => {
            seen.can_free = false;
            seen.kept = Some(
                result["message"]
                    .as_str()
                    .unwrap_or("Its freeing needs attention in Workspace Cleanup")
                    .to_owned(),
            );
            Looked {
                session,
                seen,
                freed: None,
                error: None,
            }
        }
        Err(error) => {
            seen.can_free = false;
            seen.kept = Some(error.to_string());
            Looked {
                session,
                seen,
                freed: None,
                error: None,
            }
        }
    }
}
