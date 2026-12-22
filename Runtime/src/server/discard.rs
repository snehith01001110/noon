//! WL4: `session.discard.preview` and `session.discard` on the control loop
//! (`crate::workspace_discard` has the rules and does the deleting, on its own
//! thread). The user's confirmation is recorded before anything is deleted, so
//! a removal cut short is finished by itself, now or after a restart.

use super::*;
use crate::workspace_discard::{self, Target, INTENT};
use std::collections::{BTreeMap, HashMap};

#[derive(Default)]
pub(super) struct Discards {
    /// Removals running now: the reconciliation keys each holds.
    running: HashMap<String, Vec<u64>>,
    /// When an unfinished removal is tried again, in this runtime.
    retry: HashMap<String, Instant>,
    emptying: Option<std::thread::JoinHandle<()>>,
    /// Folders wait in `<data>/removing`: at the start, and after a removal.
    emptied: bool,
}

/// Why a removal runs.
enum Reason {
    /// The user confirmed, and waits for this reply.
    Asked(String),
    /// Confirmed earlier and not finished.
    Unfinished,
    /// Swept: a removed task that holds nothing (`auto_free_tick`).
    Swept,
}

pub(super) struct Discarded {
    id: String,
    ids: Vec<String>,
    reason: Reason,
    result: std::result::Result<Vec<String>, workspace_discard::Failure>,
}

#[derive(Deserialize, serde::Serialize)]
#[serde(deny_unknown_fields)]
struct Intent {
    version: u32,
    /// Each workspace's state as the user confirmed it.
    states: BTreeMap<String, String>,
}

impl Discards {
    pub(super) fn idle(&self) -> bool {
        self.running.is_empty()
    }
}

const RETRY: Duration = Duration::from_secs(10 * 60);

impl Server {
    /// Refuses while anything still uses the task, a copy or their projects.
    fn discardable(&self, ids: &[String]) -> Result<()> {
        for id in ids {
            let session = self.db.session(id)?;
            if self.runners.contains_key(id)
                || !matches!(
                    session.state.as_str(),
                    "stopped" | "exited" | "failed" | "interrupted"
                )
            {
                bail!("Stop the task before removing it; nothing was deleted");
            }
            if self.terminals.shells.open_in(Path::new(&session.workspace)) {
                bail!("A terminal is open in this task's workspace; close it, then remove the task. Nothing was deleted");
            }
            if self.merging
                || self.copies.task_of(id).is_some()
                || self.git_writing(id)
                || self.reconciling.values().any(|pending| pending == id)
                || self.repository_operating(&session.project_id, false)
            {
                // Usually over in a moment (a look at it): the app asks again.
                return Err(protocol::Busy("This task is busy (a merge, cleanup or Git operation is running); remove it after it finishes. Nothing was deleted").into());
            }
        }
        Ok(())
    }

    /// What deleting the task and its copies would lose. Reads only.
    pub(super) fn discard_preview(&mut self, request: &Request) -> Result<()> {
        let id = field(&request.params, "id")?.to_owned();
        self.auto_free_yield();
        self.refuse_copy(&id)?;
        let ids = self.with_copies(&id)?;
        self.discardable(&ids)?;
        let mut targets = Vec::new();
        for id in &ids {
            let session = self.db.session(id)?;
            let repository =
                crate::repository_identity::load_record(&self.db.0, &session.project_id).ok();
            targets.push((session, repository));
        }
        let data = self.dir.clone();
        self.queue_inspection(request.id.clone(), move || {
            let deadline = Instant::now() + Duration::from_secs(25);
            let mut found = Vec::new();
            for (session, repository) in &targets {
                found.push(
                    workspace_discard::look(session, repository.as_ref(), &data, deadline)?
                        .json(session),
                );
            }
            Ok(json!({"id": id, "workspaces": found}))
        })
    }

    /// `session.discard {id, confirmed, states}`: the reply comes when the
    /// task is gone (`discard_done`).
    pub(super) fn discard(&mut self, request: &Request) -> Result<()> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Params {
            id: String,
            confirmed: bool,
            states: BTreeMap<String, String>,
        }
        let params: Params = serde_json::from_value(request.params.clone())?;
        if !params.confirmed {
            bail!("Confirm deleting the task and its work; nothing was deleted");
        }
        self.refuse_copy(&params.id)?;
        let ids = self.with_copies(&params.id)?;
        self.discardable(&ids)?;
        if ids.iter().any(|id| !params.states.contains_key(id)) {
            bail!("This task's work wasn't looked at first; nothing was deleted");
        }
        let intent = Intent {
            version: 1,
            states: params.states,
        };
        self.db.0.execute(
            "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            [
                format!("{INTENT}{}", params.id),
                serde_json::to_string(&intent)?,
            ],
        )?;
        let reason = Reason::Asked(request.id.clone());
        if let Err(error) = self.start_discard(&params.id, ids, Some(intent.states), reason) {
            self.forget_intent(&params.id);
            return Err(error);
        }
        Ok(())
    }

    /// The user confirmed removing this task and that hasn't finished.
    pub(super) fn discard_pending(&self, id: &str) -> Result<bool> {
        Ok(self.db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM metadata WHERE key=?1)",
            [format!("{INTENT}{id}")],
            |r| r.get(0),
        )?)
    }

    fn forget_intent(&self, id: &str) {
        if let Err(error) = self.db.0.execute(
            "DELETE FROM metadata WHERE key=?1",
            [format!("{INTENT}{id}")],
        ) {
            diag!("removing task {id}: its record wasn't cleared: {error}");
        }
    }

    /// Whether a removed task that holds nothing can go now; it goes on its own
    /// thread.
    pub(super) fn sweep(&mut self, id: &str) -> Result<()> {
        let ids = self.with_copies(id)?;
        self.discardable(&ids)?;
        self.start_discard(id, ids, None, Reason::Swept)
    }

    fn start_discard(
        &mut self,
        id: &str,
        ids: Vec<String>,
        states: Option<BTreeMap<String, String>>,
        reason: Reason,
    ) -> Result<()> {
        let mut targets = Vec::new();
        for each in &ids {
            let session = self.db.session(each)?;
            let retiring: bool = self.db.0.query_row(
                "SELECT EXISTS(SELECT 1 FROM metadata WHERE key=?1)",
                [format!("removed_project:{}", session.project_id)],
                |r| r.get(0),
            )?;
            targets.push(Target {
                repository: crate::repository_identity::load_record(
                    &self.db.0,
                    &session.project_id,
                )
                .ok(),
                expected: states.as_ref().and_then(|s| s.get(each).cloned()),
                retiring: retiring
                    && !crate::workspace_cleanup_journal::cleanup_unfinished(
                        &self.db.0,
                        &session.project_id,
                    )
                    .unwrap_or(true),
                session,
            });
        }
        // Merges, cleanups, resumes and Git writes of these tasks wait, as
        // they do for a cleanup.
        let mut keys = Vec::new();
        for each in &ids {
            let key = u64::MAX / 2 - self.next_inspection;
            self.next_inspection += 1;
            self.reconciling.insert(key, each.clone());
            keys.push(key);
        }
        self.discards.running.insert(id.to_owned(), keys);
        let data = self.dir.clone();
        let tx = self.tx.clone();
        let task = id.to_owned();
        let spawned = std::thread::Builder::new()
            .name("atlas-discard".into())
            .spawn(move || {
                let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    workspace_discard::discard(&targets, &data)
                }))
                .unwrap_or_else(|_| {
                    Err(workspace_discard::Failure {
                        error: anyhow::anyhow!("The removal ended unexpectedly"),
                        begun: true,
                    })
                });
                let _ = tx.send(Message::Discarded(Box::new(Discarded {
                    id: task,
                    ids,
                    reason,
                    result,
                })));
            });
        if let Err(error) = spawned {
            for key in self.discards.running.remove(id).unwrap_or_default() {
                self.reconciling.remove(&key);
            }
            return Err(error.into());
        }
        Ok(())
    }

    pub(super) fn discard_done(&mut self, done: Discarded) {
        let Discarded {
            id,
            ids,
            reason,
            result,
        } = done;
        for key in self.discards.running.remove(&id).unwrap_or_default() {
            self.reconciling.remove(&key);
        }
        self.discards.emptied = false;
        // The user's removal is over: the background goes on.
        if let Reason::Asked(_) = reason {
            self.auto_free_resume();
        }
        let answer = match result {
            Ok(notes) => self
                .drop_records(&ids)
                .map(|()| {
                    self.discards.retry.remove(&id);
                    json!({"id": id, "removed": true, "notes": notes})
                })
                .inspect_err(|error| {
                    self.discards
                        .retry
                        .insert(id.clone(), Instant::now() + RETRY);
                    diag!("removing task {id}: its record stays for now: {error:#}");
                    if let Reason::Swept = reason {
                        self.auto_free_kept(&id, "Its record couldn't be deleted");
                    }
                }),
            Err(failure) => self.discard_failed(&id, &ids, &reason, failure),
        };
        if let Reason::Asked(request) = reason {
            self.reply(Response::new(request, answer));
        }
    }

    fn discard_failed(
        &mut self,
        id: &str,
        ids: &[String],
        reason: &Reason,
        failure: workspace_discard::Failure,
    ) -> Result<Value> {
        let error = failure.error;
        if let Reason::Swept = reason {
            // Holds work, is in use, or a passing failure: looked at again later.
            self.auto_free_kept(id, &format!("{error:#}"));
            return Err(error);
        }
        diag!("removing task {id}: {error:#}");
        // Nothing was deleted, now or before an interruption: the user decides
        // again. Otherwise the rest is finished by itself.
        let untouched = !failure.begun
            && ids.iter().all(|each| {
                self.db
                    .session(each)
                    .is_ok_and(|s| Path::new(&s.workspace).is_dir())
            });
        if untouched || !failure.begun && matches!(reason, Reason::Asked(_)) {
            self.forget_intent(id);
            return Err(error);
        }
        self.discards
            .retry
            .insert(id.to_owned(), Instant::now() + RETRY);
        // Out of the list: the user removed it, and it can't run again.
        for each in ids {
            if let Ok(mut session) = self.db.session(each) {
                session.archived = true;
                session.attention = false;
                let _ = self.db.save_session(&session);
            }
        }
        Err(error.context("Part of this task couldn't be deleted yet. Noon tries again by itself"))
    }

    /// Every turn of the control loop: finishes confirmed removals and empties
    /// `<data>/removing`.
    pub(super) fn discard_tick(&mut self) -> Result<()> {
        if self
            .discards
            .emptying
            .as_ref()
            .is_some_and(|thread| thread.is_finished())
        {
            self.discards.emptying = None;
        }
        if !self.discards.emptied && self.discards.emptying.is_none() {
            self.discards.emptied = true;
            if self.dir.join("removing").is_dir() {
                let data = self.dir.clone();
                self.discards.emptying = Some(
                    std::thread::Builder::new()
                        .name("atlas-removing".into())
                        .spawn(move || workspace_discard::empty_trash(&data))?,
                );
            }
        }
        if !self.discards.running.is_empty() {
            return Ok(());
        }
        let pending: Vec<(String, String)> = {
            let mut statement = self.db.0.prepare_cached(
                "SELECT key,value FROM metadata WHERE key >= ?1 AND key < ?2 ORDER BY key",
            )?;
            let rows = statement.query_map([INTENT, "workspace_discard;"], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })?;
            rows.collect::<rusqlite::Result<_>>()?
        };
        for (key, value) in pending {
            let id = key[INTENT.len()..].to_owned();
            if self
                .discards
                .retry
                .get(&id)
                .is_some_and(|at| *at > Instant::now())
            {
                continue;
            }
            let ready = serde_json::from_str::<Intent>(&value)
                .map_err(anyhow::Error::from)
                .and_then(|intent| {
                    let ids = self.with_copies(&id)?;
                    self.discardable(&ids)?;
                    Ok((intent, ids))
                });
            let started = ready.and_then(|(intent, ids)| {
                self.start_discard(&id, ids, Some(intent.states), Reason::Unfinished)
            });
            match started {
                Ok(()) => return Ok(()),
                Err(error) => {
                    diag!("finishing the removal of task {id}: {error:#}");
                    self.discards
                        .retry
                        .insert(id, Instant::now() + Duration::from_secs(30));
                }
            }
        }
        Ok(())
    }

    /// `session.archive`: out of the list, its workspace kept (apps from before
    /// WL4). The sweep deletes it once it holds nothing.
    pub(super) fn archive(&mut self, params: &Value) -> Result<Value> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Archive {
            id: String,
            archived: bool,
        }
        let params: Archive = serde_json::from_value(params.clone())?;
        if self.reconciling.values().any(|id| *id == params.id) {
            bail!("Workspace operation in progress; change chat visibility after it finishes");
        }
        self.copies_idle(&params.id)?;
        let mut session = self.db.session(&params.id)?;
        if params.archived
            && (matches!(session.state.as_str(), "preparing" | "running" | "stopping")
                || self.runners.contains_key(&params.id))
        {
            bail!(
                "Stop the session before removing it. Its workspace and history will be retained."
            );
        }
        session.archived = params.archived;
        if params.archived {
            session.attention = false;
        }
        self.db.save_session(&session)?;
        Ok(json!({}))
    }

    /// A task whose workspace a cleanup removed: the code graph forgets it.
    pub(super) fn forget_live_if_removed(&mut self, id: &str) {
        if crate::workspace_cleanup_journal::fully_removed(&self.db.0, id).unwrap_or(false) {
            if let Some(project) = self.live.drop_session(id) {
                self.codegraph.drop_session(&project, id);
            }
        }
    }
}
