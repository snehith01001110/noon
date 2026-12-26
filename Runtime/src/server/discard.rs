//! WL4: `session.discard.preview` and `session.discard` on the control loop
//! (`crate::workspace_discard` has the rules and does the deleting, on its own
//! thread). The user's confirmation is recorded before anything is deleted, so
//! a removal cut short is finished by itself, now or after a restart.
//!
//! NL1: a workspace freed (by the scheduler, or in Workspace Cleanup) goes the
//! same way with its task's record kept. Nobody confirmed that, so one cut
//! short before its folder went is forgotten, and looked at afresh.

use super::*;
use crate::{
    workspace_discard::{self, Consent, Target, Wanted, INTENT},
    workspace_loss::{self, Made},
};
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
    /// By itself (`auto_free_tick`): a removed task that holds nothing, or a
    /// workspace to free.
    Swept,
}

/// NL1: the task's record stays; only its workspace goes.
#[derive(Clone, Deserialize, serde::Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Free {
    /// The branch its work must be in; None for a task the user removed, whose
    /// work may be in any other branch.
    pub(super) target: Option<String>,
    /// The workspace's commit when it was looked at.
    pub(super) head: Option<String>,
    /// Its size, when a look measured it.
    pub(super) bytes: Option<u64>,
    /// Listed under "Freed automatically".
    pub(super) by_itself: bool,
}

/// What allows the workspaces of a removal to go.
pub(super) enum Permission {
    /// Each one's state as the user confirmed it.
    Told(BTreeMap<String, String>),
    Nothing,
    Records,
    Free(Free, Option<Wanted>),
}

type Removed = (Vec<workspace_discard::Left>, bool);

pub(super) struct Discarded {
    id: String,
    ids: Vec<String>,
    reason: Reason,
    free: Option<Free>,
    records_only: bool,
    retire_freed: Vec<String>,
    result: std::result::Result<Removed, workspace_discard::Failure>,
}

#[derive(Deserialize, serde::Serialize)]
#[serde(deny_unknown_fields)]
struct Intent {
    version: u32,
    /// Each workspace's state as the user confirmed it.
    states: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    free: Option<Free>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    records_only: bool,
}

impl Discards {
    pub(super) fn idle(&self) -> bool {
        self.running.is_empty()
    }
    /// There is something new in `<data>/removing`.
    pub(super) fn look_again(&mut self) {
        self.emptied = false;
    }
}

const RETRY: Duration = Duration::from_secs(60);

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
                || self.attaching(id)
                || self.reconciling.values().any(|pending| pending == id)
                || self.repository_operating(&session.project_id, false)
            {
                // Usually over in a moment (a look at it): the app asks again.
                return Err(protocol::Busy("This task is busy (a merge, cleanup or Git operation is running); remove it after it finishes. Nothing was deleted").into());
            }
        }
        Ok(())
    }

    /// What a file missing from the task's workspace says.
    pub(super) fn made(&self, session: &Session) -> Result<Made> {
        if crate::workspace_cleanup_journal::interrupted(&self.db.0, &session.id)?.is_some() {
            return Ok(Made::HalfDeleted);
        }
        // Without a starting commit its creation never finished, or it is a task of a
        // version before that was recorded: then its agent ran, and printed something.
        let ran: bool = session.base_commit.is_some()
            || session.resumes > 0
            || self.db.0.query_row(
                "SELECT EXISTS(SELECT 1 FROM output WHERE session_id=?1)
                    OR EXISTS(SELECT 1 FROM output_status WHERE session_id=?1)",
                [&session.id],
                |r| r.get(0),
            )?;
        Ok(if ran { Made::Whole } else { Made::Unfinished })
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
            let made = self.made(&session)?;
            targets.push((session, repository, made));
        }
        let data = self.dir.clone();
        self.queue_inspection(request.id.clone(), move || {
            let deadline = Instant::now() + Duration::from_secs(25);
            let mut found = Vec::new();
            for (session, repository, made) in &targets {
                let repository = repository.as_ref();
                if let Some(repository) = repository.filter(|_| *made == Made::HalfDeleted) {
                    workspace_loss::restore_ignore_files(session, repository, &data);
                }
                found.push(
                    workspace_loss::look(session, repository, &data, *made, deadline)?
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
        let reason = Reason::Asked(request.id.clone());
        self.start_recorded(&params.id, ids, Permission::Told(params.states), reason)
    }

    /// Records what is about to be deleted, then starts.
    fn start_recorded(
        &mut self,
        id: &str,
        ids: Vec<String>,
        permission: Permission,
        reason: Reason,
    ) -> Result<()> {
        let (states, free) = match &permission {
            Permission::Told(states) => (states.clone(), None),
            Permission::Nothing | Permission::Records => Default::default(),
            Permission::Free(free, _) => (BTreeMap::new(), Some(free.clone())),
        };
        let intent = Intent {
            version: 1,
            states,
            free,
            records_only: matches!(permission, Permission::Records),
        };
        self.db.0.execute(
            "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            [format!("{INTENT}{id}"), serde_json::to_string(&intent)?],
        )?;
        self.start_discard(id, ids, permission, reason)
            .inspect_err(|_| self.forget_intent(id))
    }

    /// NL1: frees one finished task's workspace by itself; `wanted` is asked
    /// right before its folder goes.
    pub(super) fn free_by_itself(&mut self, id: &str, free: Free, wanted: Wanted) -> Result<()> {
        let ids = vec![id.to_owned()];
        self.discardable(&ids)?;
        self.start_recorded(id, ids, Permission::Free(free, Some(wanted)), Reason::Swept)
    }

    /// `session.workspace.cleanup.commit`: the user's Free of one workspace whose
    /// check said its work is merged. That is judged again as it goes; what else
    /// happens in the repository meanwhile doesn't matter.
    pub(super) fn free_asked(&mut self, request: &Request) -> Result<()> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct CleanupCommit {
            request: crate::workspace_cleanup_journal::Request,
            external_writers_closed: bool,
        }
        let params: CleanupCommit = serde_json::from_value(request.params.clone())?;
        let id = params.request.session_id.clone();
        let session = self.db.session(&id)?;
        params.request.validate(&session)?;
        // Version 1 agreed to the files going, not the branch; no app sends it now.
        if params.request.version != 2 {
            bail!("This cleanup request is from an older version of Noon; no files removed");
        }
        if self.runners.contains_key(&id)
            || !matches!(
                session.state.as_str(),
                "stopped" | "exited" | "failed" | "interrupted"
            )
        {
            bail!("Stop the session before cleanup; no files removed");
        }
        // T1: never from under the user's own terminal there.
        if self.terminals.shells.open_in(Path::new(&session.workspace)) {
            bail!("A terminal is open in this workspace; close it, then free the workspace. No files removed");
        }
        if !params.external_writers_closed {
            bail!("Close external editors and terminals through deletion, then confirm");
        }
        let status = crate::workspace_cleanup_journal::status(&self.db.0, &id)?;
        if status["kind"] == "removed" {
            self.reply(Response::new(
                request.id.clone(),
                Ok(json!({"version":1,"session_id":id,"kind":"completed",
                    "message":status["message"],"mutation_performed":false})),
            ));
            return Ok(());
        }
        let ids = vec![id.clone()];
        self.discardable(&ids)?;
        let free = Free {
            target: Some(params.request.target_ref),
            head: Some(params.request.expected_head),
            bytes: None,
            by_itself: false,
        };
        self.start_recorded(
            &id,
            ids,
            Permission::Free(free, None),
            Reason::Asked(request.id.clone()),
        )
    }

    /// The user confirmed removing this task and that hasn't finished.
    pub(super) fn discard_pending(&self, id: &str) -> Result<bool> {
        Ok(self.db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM metadata WHERE key=?1)",
            [format!("{INTENT}{id}")],
            |r| r.get(0),
        )?)
    }

    /// As above, for the whole task and not a freeing of its workspace.
    pub(super) fn discard_confirmed(&self, id: &str) -> Result<bool> {
        let intent = auto_free::metadata(&self.db, &format!("{INTENT}{id}"))?;
        Ok(intent
            .and_then(|raw| serde_json::from_str::<Intent>(&raw).ok())
            .is_some_and(|intent| intent.free.is_none()))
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
        self.start_discard(id, ids, Permission::Nothing, Reason::Swept)
    }

    /// Delete records whose workspace was already freed, on the same worker as Remove.
    pub(super) fn discard_records(
        &mut self,
        ids: Vec<String>,
        request: Option<String>,
    ) -> Result<()> {
        self.discardable(&ids)?;
        let id = ids[0].clone();
        match request {
            Some(request) => {
                self.start_recorded(&id, ids, Permission::Records, Reason::Asked(request))
            }
            None => self.start_discard(&id, ids, Permission::Records, Reason::Swept),
        }
    }

    fn start_discard(
        &mut self,
        id: &str,
        ids: Vec<String>,
        permission: Permission,
        reason: Reason,
    ) -> Result<()> {
        let mut targets = Vec::new();
        let mut histories = Vec::new();
        let mut retire_freed = Vec::new();
        for each in &ids {
            let session = self.db.session(each)?;
            if matches!(permission, Permission::Free(..)) {
                if session.archived {
                    let candidates = self.with_copies(each)?;
                    let other_folders_gone = candidates
                        .iter()
                        .filter(|copy| *copy != each)
                        .try_fold(true, |gone, copy| -> Result<bool> {
                            Ok(gone
                                && crate::workspace_cleanup_journal::fully_removed(
                                    &self.db.0, copy,
                                )?)
                        })?;
                    if other_folders_gone && self.discardable(&candidates).is_ok() {
                        for candidate in &candidates {
                            histories.push(workspace_loss::own_path(
                                &self.db.session(candidate)?,
                                &self.dir,
                            )?);
                        }
                        retire_freed = candidates;
                    }
                }
            } else {
                histories.push(workspace_loss::own_path(&session, &self.dir)?);
            }
            if matches!(permission, Permission::Records) {
                continue;
            }
            // Freed before: whoever uses what is left of its branch keeps it, and the
            // records go all the same.
            if matches!(reason, Reason::Swept)
                && matches!(permission, Permission::Nothing)
                && crate::workspace_cleanup_journal::fully_removed(&self.db.0, each)?
            {
                continue;
            }
            targets.push(Target {
                repository: crate::repository_identity::load_record(
                    &self.db.0,
                    &session.project_id,
                )
                .ok(),
                consent: match &permission {
                    Permission::Told(states) => states
                        .get(each)
                        .cloned()
                        .map_or(Consent::Nothing, Consent::Told),
                    Permission::Nothing | Permission::Records => Consent::Nothing,
                    Permission::Free(free, _) => {
                        free.target
                            .clone()
                            .map_or(Consent::Nothing, |into| Consent::Merged {
                                into,
                                head: free.head.clone(),
                            })
                    }
                },
                // The user's Free confirmed that nothing uses it.
                unused: !matches!(&permission, Permission::Free(free, _) if !free.by_itself),
                wanted: match &permission {
                    Permission::Free(_, wanted) => wanted.clone(),
                    _ => None,
                },
                made: self.made(&session)?,
                left: self.left_at(each)?,
                session,
            });
        }
        // Merges, cleanups, resumes and Git writes of these tasks wait, as
        // they do for a cleanup.
        let mut keys = Vec::new();
        let guarded = if retire_freed.is_empty() {
            &ids
        } else {
            &retire_freed
        };
        for each in guarded {
            let key = u64::MAX / 2 - self.next_inspection;
            self.next_inspection += 1;
            self.reconciling.insert(key, each.clone());
            keys.push(key);
        }
        self.discards.running.insert(id.to_owned(), keys);
        let data = self.dir.clone();
        let tx = self.tx.clone();
        let task = id.to_owned();
        let records_only = matches!(permission, Permission::Records);
        let mut free = match permission {
            Permission::Free(free, _) => Some(free),
            _ => None,
        };
        let spawned = std::thread::Builder::new()
            .name("atlas-discard".into())
            .spawn(move || {
                let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    if let Some(free) = free.as_mut().filter(|free| free.bytes.is_none()) {
                        free.bytes =
                            workspace_loss::size(&targets[0].session, Duration::from_secs(120));
                    }
                    for id in &ids {
                        crate::task_temp::check_unused(&data, id).map_err(|error| {
                            workspace_discard::Failure {
                                error,
                                begun: false,
                            }
                        })?;
                    }
                    let left = workspace_discard::discard(&targets, &data)?;
                    for id in &ids {
                        // AT1: also what a start that failed left unmoved.
                        let files = crate::attachments::remove_uploads(&data, id);
                        files
                            .and_then(|()| crate::task_temp::remove(&data, id))
                            .map_err(|error| workspace_discard::Failure {
                                error: error.context("Removing the task's temporary files"),
                                begun: true,
                            })?;
                    }
                    let kept_history = crate::agent_history::remove(&histories)
                        .map_err(|error| workspace_discard::Failure { error, begun: true })?;
                    Ok((left, kept_history))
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
                    free,
                    records_only,
                    retire_freed,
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
            free,
            records_only,
            retire_freed,
            result,
        } = done;
        for key in self.discards.running.remove(&id).unwrap_or_default() {
            self.reconciling.remove(&key);
        }
        self.discards.emptied = false;
        workspace_discard::step("database");
        if let Some(free) = free {
            return self.free_done(&id, reason, free, retire_freed, result);
        }
        // The user's removal is over: the background goes on.
        if let Reason::Asked(_) = reason {
            self.auto_free_resume();
        }
        let answer = match result {
            Ok((left, kept_history)) => self
                .note_left(&left)
                .and_then(|()| self.drop_records(&ids))
                .map(|()| {
                    self.discards.retry.remove(&id);
                    let mut notes: Vec<&str> =
                        left.iter().filter_map(|l| l.note.as_deref()).collect();
                    if kept_history {
                        let note =
                            "Some Codex history was kept because it couldn’t be confirmed safe to delete.";
                        diag!("removing task {id}: {note}");
                        notes.push(note);
                    }
                    if records_only {
                        json!({})
                    } else {
                        json!({"id": id, "removed": true, "notes": notes})
                    }
                })
                .inspect_err(|error| {
                    self.discards
                        .retry
                        .insert(id.clone(), Instant::now() + RETRY);
                    diag!("removing task {id}: its record stays for now: {error:#}");
                    if let Reason::Swept = reason {
                        let why = "its record couldn't be deleted".to_owned();
                        self.auto_free_refused(&id, Some(why));
                    }
                }),
            Err(failure) => self.discard_failed(&id, &ids, &reason, failure),
        };
        if let Reason::Asked(request) = reason {
            self.reply(Response::new(request, answer));
        }
    }

    /// The freeing of a workspace ended.
    fn free_done(
        &mut self,
        id: &str,
        reason: Reason,
        free: Free,
        retire_freed: Vec<String>,
        result: std::result::Result<Removed, workspace_discard::Failure>,
    ) {
        let answer = match result {
            Ok((left, history_kept)) => {
                let notes: Vec<String> = left.iter().filter_map(|l| l.note.clone()).collect();
                let note = (!notes.is_empty()).then(|| notes.join(" "));
                if history_kept {
                    diag!("removing task {id}: Some Codex history could not be safely removed");
                }
                self.note_left(&left)
                    .and_then(|()| self.freed(id, &free, note.clone(), &retire_freed))
                    .map(|()| {
                        json!({"version":1,"session_id":id,"kind":"removed","mutation_performed":true,
                            "removed_file_bytes":free.bytes,
                            "message":crate::workspace_cleanup_journal::freed_message(note.as_deref())})
                    })
            }
            Err(failure) => Err(failure.error),
        };
        if let Err(error) = &answer {
            // Its folder is still there: nothing was deleted, and the next look decides
            // again. Otherwise the rest is finished by itself.
            let whole = self
                .db
                .session(id)
                .is_ok_and(|s| std::fs::symlink_metadata(&s.workspace).is_ok());
            if whole {
                self.forget_intent(id);
            } else {
                self.discards
                    .retry
                    .insert(id.to_owned(), Instant::now() + RETRY);
            }
            diag!("freeing the workspace of {id}: {error:#}");
        }
        if let Reason::Swept = reason {
            self.auto_free_ended(id, answer.as_ref().err().map(|error| format!("{error:#}")));
        }
        if let Reason::Asked(request) = reason {
            let answer = answer.map_err(|error| {
                if self.discard_pending(id).unwrap_or(false) {
                    error.context("The workspace is deleted; Noon finishes the rest by itself")
                } else {
                    error
                }
            });
            self.reply(Response::new(request, answer));
        }
    }

    /// Its folder, registration, ISO entry and branch are gone: recorded, listed
    /// when it went by itself, and with a removed task its record goes too.
    fn freed(
        &mut self,
        id: &str,
        free: &Free,
        note: Option<String>,
        retire_freed: &[String],
    ) -> Result<()> {
        let session = self.db.session(id)?;
        let tx = self.db.0.unchecked_transaction()?;
        crate::workspace_cleanup_journal::record_freed(&tx, id, note)?;
        tx.execute(
            "DELETE FROM metadata WHERE key=?1",
            [format!("{INTENT}{id}")],
        )?;
        tx.commit()?;
        self.discards.retry.remove(id);
        self.auto_free.seen.remove(id);
        self.forget_live_if_removed(id);
        // A failed creation without a folder took no space to tell of.
        if free.by_itself && (session.base_commit.is_some() || free.bytes.is_some()) {
            self.auto_freed(&session, free.bytes)?;
        }
        // With a copy still kept the record stays, and the sweep takes both later.
        if !retire_freed.is_empty() {
            self.drop_records(retire_freed)?;
        } else if session.archived {
            if let Err(error) = self.delete_task(id, None) {
                diag!("removed task {id}: its record stays for now: {error:#}");
            }
        }
        Ok(())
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
            self.auto_free_refused(id, Some(format!("{error:#}")));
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
                    let Some(free) = intent.free else {
                        let ids = self.with_copies(&id)?;
                        self.discardable(&ids)?;
                        let permission = if intent.records_only {
                            Permission::Records
                        } else {
                            Permission::Told(intent.states)
                        };
                        return Ok(Some((permission, ids)));
                    };
                    let folder = self.db.session(&id)?.workspace;
                    if std::fs::symlink_metadata(folder).is_ok() {
                        // Cut short before anything was deleted.
                        self.forget_intent(&id);
                        return Ok(None);
                    }
                    let ids = vec![id.clone()];
                    self.discardable(&ids)?;
                    Ok(Some((Permission::Free(free, None), ids)))
                });
            let started = ready.and_then(|ready| {
                let Some((permission, ids)) = ready else {
                    return Ok(false);
                };
                self.start_discard(&id, ids, permission, Reason::Unfinished)?;
                Ok(true)
            });
            match started {
                Ok(false) => {}
                Ok(true) => return Ok(()),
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
