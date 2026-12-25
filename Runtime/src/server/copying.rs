//! XP6: preparing a task's copies of other projects (`crate::copies`). The
//! task's own workspace first, as today; then (PL2) every copy at once, each
//! through the same worker (`prepare`: its owner intent, its project's lock, 45 s
//! once locked, the 10-minute queue), each worker holding only its own project's
//! lock; on
//! success the same proofs as `launch` up to `save_prepared_session`, without a
//! supervisor. The task's agent starts when the last copy is prepared. A copy's
//! preparation is never counted as a task and never takes input, resize, stop
//! or output. A failure fails the task naming the project, keeps every
//! workspace already created, and starts no agent.
use super::*;
use std::collections::VecDeque;

/// A task whose copies are being prepared.
pub(super) struct Pending {
    /// The copies still to prepare, each with its project's identity.
    queue: VecDeque<(Session, crate::repository_identity::Repository)>,
    /// The task's own workspace, proven and saved when it was prepared; its
    /// agent starts after the last copy.
    launch: Option<(
        Session,
        crate::repository_identity::Repository,
        crate::repository_identity::Worktree,
        iso_code::restricted::OwnerIntent,
        iso_code::restricted::OwnerRecord,
    )>,
    /// PL2: the first copy that couldn't be prepared; the task fails with it once
    /// its other copies, prepared beside it, have finished their checkouts.
    failed: Option<String>,
}

#[derive(Default)]
pub(super) struct Copies {
    /// Tasks whose copies are being prepared.
    pending: HashMap<String, Pending>,
    /// Each copy being prepared, and its task.
    task_of: HashMap<String, String>,
}

impl Copies {
    /// The task a preparing copy belongs to.
    /// A task whose copies are being prepared (PL1 keeps its start's clock).
    pub(super) fn is_pending(&self, task: &str) -> bool {
        self.pending.contains_key(task)
    }
    pub(super) fn task_of(&self, id: &str) -> Option<&String> {
        self.task_of.get(id)
    }
}

impl Server {
    /// The copies' records for a launch, validated before anything is saved:
    /// at most 8, no repeated project nor the task's own, each project visible
    /// and its repository identity valid, each id new.
    pub(super) fn copy_records(
        &self,
        task: &Session,
        also: &[crate::copies::Also],
    ) -> Result<Vec<(Session, crate::repository_identity::Repository)>> {
        if also.len() > crate::copies::LIMIT {
            bail!(
                "A task can also work in at most {} other projects",
                crate::copies::LIMIT
            );
        }
        let mut seen = std::collections::HashSet::new();
        let mut records = Vec::new();
        for item in also {
            let id = crate::ids::Uuid::parse_str(&item.id)?.to_string();
            if item.project_id == task.project_id || !seen.insert(item.project_id.clone()) {
                bail!("Each other project a task works in is named once, and never its own");
            }
            if id == task.id || records.iter().any(|(s, _): &(Session, _)| s.id == id) {
                bail!("session id already belongs to a different launch");
            }
            self.db.require_visible_project(&item.project_id)?;
            let identity = crate::repository_identity::load(&self.db.0, &item.project_id)?;
            identity.validate()?;
            let item = crate::copies::Also {
                id,
                project_id: item.project_id.clone(),
            };
            records.push((crate::copies::record(task, &item, &self.dir), identity));
        }
        Ok(records)
    }

    /// Whether an existing task was started with exactly these copies.
    pub(super) fn same_copies(&self, task: &str, also: &[crate::copies::Also]) -> Result<bool> {
        let copies = crate::copies::of(&self.db.0, task)?;
        Ok(copies.len() == also.len()
            && copies.iter().zip(also).all(|(copy, item)| {
                crate::ids::Uuid::parse_str(&item.id).is_ok_and(|id| id.to_string() == copy.id)
                    && copy.project_id == item.project_id
            }))
    }

    /// Records the copies a just-prepared task waits for.
    pub(super) fn await_copies(
        &mut self,
        task: &str,
        copies: Vec<(Session, crate::repository_identity::Repository)>,
    ) {
        if !copies.is_empty() {
            self.copies.pending.insert(
                task.to_owned(),
                Pending {
                    queue: copies.into(),
                    launch: None,
                    failed: None,
                },
            );
        }
    }

    /// Tasks preparing or running (`MAX_RUNNING`): copies aren't counted.
    pub(super) fn running_tasks(&self) -> usize {
        self.runners
            .keys()
            .filter(|id| self.copies.task_of(id).is_none())
            .count()
    }

    /// A worker finished a workspace: a copy's is proven and saved and the next
    /// copy (or the task's agent) follows; a task with copies proves and saves
    /// its own and prepares them; any other task launches as before. Every error
    /// on the way is the task's (`copy_failed`, `task_failed`), never left for
    /// the caller to charge to a copy.
    pub(super) fn workspace_prepared(
        &mut self,
        id: &str,
        identity: crate::repository_identity::Repository,
        worktree: crate::repository_identity::Worktree,
        owner_intent: iso_code::restricted::OwnerIntent,
    ) -> Result<()> {
        if let Some(task) = self.copies.task_of.remove(id) {
            return match self.prove_prepared(id, &identity, &worktree, &owner_intent) {
                Ok(_) => self.next_copy(&task),
                Err(error) => self.copy_failed(&task, id, format!("{error:#}")),
            };
        }
        if self.copies.pending.contains_key(id) {
            // Bound and saved now, so a copy that fails leaves it inspectable.
            return match self.prove_prepared(id, &identity, &worktree, &owner_intent) {
                Ok((session, owner_record)) => {
                    self.start_times
                        .mark(id, super::start_timing::Phase::Baseline);
                    self.start_times
                        .doing(id, super::start_timing::Doing::Copies);
                    if let Some(pending) = self.copies.pending.get_mut(id) {
                        pending.launch =
                            Some((session, identity, worktree, owner_intent, owner_record));
                    }
                    self.next_copy(id)
                }
                Err(error) => self.task_failed(id, format!("{error:#}")),
            };
        }
        self.launch(id, identity, worktree, owner_intent)
    }

    /// Prepares the task's copies, all at once (PL2), or starts the task's agent
    /// once the last is prepared.
    fn next_copy(&mut self, task: &str) -> Result<()> {
        let Some(pending) = self.copies.pending.get_mut(task) else {
            return Ok(());
        };
        let queued: Vec<_> = pending.queue.drain(..).collect();
        for (copy, identity) in queued {
            self.copies.task_of.insert(copy.id.clone(), task.to_owned());
            match self.prepare(&copy, &identity) {
                Ok(runner) => {
                    self.runners.insert(copy.id.clone(), runner);
                }
                Err(error) => {
                    self.copies.task_of.remove(&copy.id);
                    // The copies already started finish first (`copy_failed`).
                    return self.copy_failed(task, &copy.id, format!("{error:#}"));
                }
            }
        }
        // Copies still preparing: the agent (or the failure) waits for the last.
        if self.copies.task_of.values().any(|t| t == task) {
            return Ok(());
        }
        if let Some(error) = self.copies.pending.get(task).and_then(|p| p.failed.clone()) {
            return self.task_failed(task, error);
        }
        let pending = self.copies.pending.remove(task).expect("pending");
        let Some((_, identity, worktree, owner_intent, owner_record)) = pending.launch else {
            return self.task_failed(task, "The task's own workspace wasn't prepared".into());
        };
        // The task's record now (its copies saved their own meanwhile).
        let session = self.db.session(task)?;
        self.start_times
            .mark(task, super::start_timing::Phase::Copies);
        if let Err(error) = self.supervise(
            &session,
            identity,
            worktree,
            owner_intent,
            owner_record,
            false,
        ) {
            return self.task_failed(task, format!("{error:#}"));
        }
        Ok(())
    }

    /// A workspace's preparation failed (or timed out), as the worker or the
    /// deadline reports it: a copy's fails its task naming the project.
    pub(super) fn preparation_failed(&mut self, id: &str, error: String) -> Result<()> {
        if let Some(task) = self.copies.task_of.remove(id) {
            return self.copy_failed(&task, id, error);
        }
        self.task_failed(id, error)
    }

    /// A copy couldn't be prepared: it is failed with its reason and its task
    /// with "Couldn't prepare NAME: REASON"; every workspace is kept.
    fn copy_failed(&mut self, task: &str, copy: &str, error: String) -> Result<()> {
        self.reap(copy);
        let mut record = self.db.session(copy)?;
        if record.state == "preparing" {
            record.state = "failed".into();
            record.error = Some(error.clone());
            self.db.save_session(&record)?;
        }
        let name = self.project_name(&record.project_id);
        let error = format!("Couldn't prepare {name}: {error}");
        // PL2: its other copies, prepared beside it, finish their checkouts
        // first (a worker is never stopped mid-checkout); the task then fails
        // with the first failure and every workspace created is kept.
        if let Some(pending) = self.copies.pending.get_mut(task) {
            pending.failed.get_or_insert(error);
            return self.next_copy(task);
        }
        self.task_failed(task, error)
    }

    /// The task fails (and with it its copies), unless it already ended (a stop
    /// or shutdown interrupted it meanwhile): no agent starts, nothing is
    /// deleted, and no invalid transition can stop the runtime.
    fn task_failed(&mut self, task: &str, error: String) -> Result<()> {
        self.copies.pending.remove(task);
        if self.db.session(task)?.state != "preparing" {
            self.reap(task);
            diag!("session {task}: preparation ended after it was interrupted: {error}");
            return Ok(());
        }
        self.fail(task, error)
    }

    pub(super) fn project_name(&self, project: &str) -> String {
        self.db
            .0
            .query_row("SELECT name FROM projects WHERE id=?1", [project], |r| {
                r.get(0)
            })
            .unwrap_or_else(|_| "another project".into())
    }

    /// Whose agent may be writing in `session`'s workspace: a copy's is its
    /// task's, so a Git write or save there waits for the task's turn too.
    pub(super) fn agent_record(&self, session: &Session) -> Session {
        session
            .copy_of
            .as_ref()
            .and_then(|task| self.db.session(task).ok())
            .unwrap_or_else(|| session.clone())
    }

    /// Requests only a task's own process takes refuse a copy whose task still
    /// exists; a copy whose task's record is gone is an ordinary ended session.
    pub(super) fn refuse_copy(&self, id: &str) -> Result<()> {
        let owned = |s: Session| s.copy_of.is_some_and(|task| self.db.session(&task).is_ok());
        if self.copies.task_of(id).is_some() || self.db.session(id).is_ok_and(owned) {
            bail!("{}", crate::copies::NOT_THE_TASK);
        }
        Ok(())
    }

    /// XP7: before a task resumes, each copy not cleaned up since must pass the
    /// task's own checks (an ended state, no cleanup pending, its recorded
    /// identity agreeing, its lock and owner unchanged); otherwise the resume
    /// is refused naming the project, and nothing changes. A cleaned-up copy is
    /// left out.
    pub(super) fn check_copies_for_resume(&self, task: &str) -> Result<()> {
        for copy in crate::copies::of(&self.db.0, task)? {
            if crate::workspace_cleanup_journal::fully_removed(&self.db.0, &copy.id)? {
                continue;
            }
            let name = self.project_name(&copy.project_id);
            let refused = |why: &str| {
                anyhow::anyhow!("Your copy of {name} can't be resumed: {why}. Nothing changed.")
            };
            // The task's own checks: a copy whose project was removed (archived
            // with it) never comes back running in a project the user can't see.
            if copy.archived || self.db.require_visible_project(&copy.project_id).is_err() {
                return Err(refused("its project was removed from Noon"));
            }
            let cleanup = crate::workspace_cleanup_journal::status(&self.db.0, &copy.id)?;
            if !matches!(copy.state.as_str(), "stopped" | "exited" | "interrupted")
                || !matches!(cleanup["kind"].as_str(), Some("not_requested" | "retained"))
                || self.git_writing(&copy.id)
                || self.reconciling.values().any(|pending| pending == &copy.id)
            {
                return Err(refused("it is busy or its cleanup is pending"));
            }
            let base = copy
                .base_commit
                .clone()
                .ok_or_else(|| refused("its workspace was never created"))?;
            let identity = crate::repository_identity::load(&self.db.0, &copy.project_id)
                .map_err(|e| refused(&format!("{e:#}")))?;
            identity
                .validate()
                .map_err(|e| refused(&format!("{e:#}")))?;
            let worktree = crate::workspace_lifecycle::binding(&self.db.0, &copy.id)?
                .ok_or_else(|| refused("its workspace identity wasn't recorded"))?;
            if !Path::new(&copy.workspace).is_dir()
                || !worktree.agrees(
                    Path::new(&copy.workspace),
                    &format!("refs/heads/{}", copy.branch),
                )
            {
                return Err(refused("its workspace is missing or contradicts the task"));
            }
            worktree
                .validate_locked(&identity)
                .map_err(|e| refused(&format!("{e:#}")))?;
            let intent = iso_code::restricted::OwnerIntent::capture(
                &copy.id,
                &copy.project_id,
                &self.dir,
                identity.root(),
                identity.common(),
            )?;
            let owner = iso_code::restricted::created_owner(&intent)
                .map_err(|e| refused(&format!("{e:#}")))?;
            if owner.base_commit != base {
                return Err(refused("its workspace ownership contradicts it"));
            }
        }
        Ok(())
    }

    /// `session.delete` (CL5): a task goes with its copies, each passing the
    /// guards a session's delete has (not busy, its workspace fully cleaned
    /// up), in one transaction, or nothing goes and the first project that
    /// blocks is named. A copy can be deleted alone under the same guards.
    pub(super) fn delete_task(&mut self, id: &str, request: Option<String>) -> Result<()> {
        let ids = self.with_copies(id)?;
        for (index, each) in ids.iter().enumerate() {
            let whose = || {
                if index == 0 {
                    String::new()
                } else {
                    let project = self
                        .db
                        .session(each)
                        .map(|s| s.project_id)
                        .unwrap_or_default();
                    format!(" (its copy of {})", self.project_name(&project))
                }
            };
            if self.runners.contains_key(each)
                || self.copies.task_of(each).is_some()
                || self.merging
                || self.git_writing(each)
                || self.reconciling.values().any(|pending| pending == each)
            {
                bail!("This task is busy{}; delete it after it finishes", whose());
            }
            if !crate::workspace_cleanup_journal::fully_removed(&self.db.0, each)? {
                bail!(
                    "Clean up this task's workspace{} before deleting it; its history is kept",
                    whose()
                );
            }
        }
        self.discard_records(ids, request)
    }

    /// A task and its copies; a copy alone.
    pub(super) fn with_copies(&self, id: &str) -> Result<Vec<String>> {
        let session = self.db.session(id)?;
        let mut ids = vec![id.to_owned()];
        if !crate::copies::is_copy(&session) {
            ids.extend(crate::copies::of(&self.db.0, id)?.into_iter().map(|c| c.id));
        }
        Ok(ids)
    }

    /// The records of tasks whose workspaces are gone, and what Noon's data
    /// folder keeps for each.
    pub(super) fn drop_records(&mut self, ids: &[String]) -> Result<()> {
        let refs: Vec<&str> = ids.iter().map(String::as_str).collect();
        // Before the records go: what appears at their place later is a stray (NL8).
        self.note_removed(ids)?;
        self.db.delete_sessions(&refs)?;
        self.auto_free_forget(ids)?;
        for each in ids {
            // TP1: its output in memory goes with it.
            self.rings.forget(each);
        }
        for each in ids {
            crate::conversation::forget(&self.dir, each);
            let _ = std::fs::remove_file(self.dir.join("stop-marks").join(each));
            let _ = std::fs::remove_file(self.dir.join("task-setup").join(format!("{each}.json")));
            if let Some(project) = self.live.drop_session(each) {
                self.codegraph.drop_session(&project, each);
            }
        }
        Ok(())
    }

    /// `session.stop` of a task preparing its copies: the copy's worker is
    /// stopped (its checkout kept) and the task, with its copies, interrupted.
    /// False when the task isn't preparing copies.
    pub(super) fn cancel_copies(&mut self, task: &str, reason: &str) -> Result<bool> {
        if self.copies.pending.remove(task).is_none() {
            return Ok(false);
        }
        // Its own checkout may still be preparing (waiting for its lock).
        if self.runners.get(task).is_some_and(|r| r.preparing) {
            self.runners.remove(task);
        }
        let preparing: Vec<String> = self
            .copies
            .task_of
            .iter()
            .filter(|(_, t)| *t == task)
            .map(|(id, _)| id.clone())
            .collect();
        for id in preparing {
            self.copies.task_of.remove(&id);
            self.runners.remove(&id);
            let mut copy = self.db.session(&id)?;
            copy.state = "interrupted".into();
            self.db.save_session(&copy)?;
        }
        let mut session = self.db.session(task)?;
        session.state = "interrupted".into();
        session.error = Some(reason.into());
        session.attention = true;
        self.db.save_session(&session)?;
        Ok(true)
    }

    /// Archive and resume act on a task's copies too: refused while any of them
    /// has a cleanup, reconciliation or Git write in flight.
    pub(super) fn copies_idle(&self, task: &str) -> Result<()> {
        for copy in crate::copies::of(&self.db.0, task)? {
            if self.git_writing(&copy.id)
                || self.reconciling.values().any(|pending| *pending == copy.id)
            {
                bail!("A workspace operation on this task's copy is in progress; try again after it finishes");
            }
        }
        Ok(())
    }

    /// At shutdown, every task still preparing its copies is interrupted.
    pub(super) fn interrupt_copies(&mut self) -> Result<()> {
        let tasks: Vec<String> = self.copies.pending.keys().cloned().collect();
        for task in tasks {
            self.cancel_copies(
                &task,
                "Workspace preparation stopped during shutdown; any checkout is retained.",
            )?;
        }
        Ok(())
    }

    /// LM4: a running task's copies hold their projects' code graph, map
    /// overlay and forecasts like any task there; an ended one's leave them.
    pub(super) fn copies_live(&mut self, task: &str, running: bool) -> Result<()> {
        for copy in crate::copies::of(&self.db.0, task)? {
            // At Started the copies are still `preparing` (the mirror runs
            // after); a copy cleaned up, failed or archived stays out.
            let ended = matches!(copy.state.as_str(), "failed")
                || copy.archived
                || crate::workspace_cleanup_journal::fully_removed(&self.db.0, &copy.id)?;
            if running && !ended {
                self.live.start(
                    &copy.id,
                    &copy.project_id,
                    PathBuf::from(&copy.workspace),
                    Instant::now(),
                    crate::protocol::now(),
                );
            } else if !running {
                self.live.stop(&copy.id);
            }
        }
        Ok(())
    }

    /// XP8: the running copy `copy` of the running task `task`, or nothing (an
    /// event naming another task's copy, or a copy no longer running, is dropped).
    fn running_copy(&self, task: &Session, copy: &str) -> Option<Session> {
        if task.state != "running" {
            return None;
        }
        self.db
            .session(copy)
            .ok()
            .filter(|c| c.copy_of.as_deref() == Some(task.id.as_str()) && c.state == "running")
    }

    /// A program's write in a copy's workspace (the copy's watcher): the copy's
    /// overlay and journal, under its own id and project; the task looks busy.
    pub(super) fn copy_written(
        &mut self,
        task: &Session,
        copy: &str,
        observation: crate::git_activity::Metadata,
    ) -> Result<()> {
        let Some(copy) = self.running_copy(task, copy) else {
            return Ok(());
        };
        let removal =
            observation.kind == "edit" && observation.value == crate::workspace_watch::REMOVE;
        if observation.source == crate::workspace_watch::SOURCE
            && observation.kind == "edit"
            && !removal
        {
            self.busy.wrote(&task.id, Instant::now());
        }
        self.live.observe(
            &copy.id,
            &observation.source,
            &observation.kind,
            &observation.value,
            observation.file_id.as_deref(),
            Instant::now(),
            crate::protocol::now(),
        );
        if removal {
            return Ok(());
        }
        // TP3: written with the journal's next batch.
        self.journal(crate::activity::Observation {
            session_id: copy.id,
            project_id: copy.project_id,
            at: crate::protocol::now(),
            source: observation.source,
            kind: observation.kind,
            value: observation.value,
            file_id: observation.file_id,
            ..Default::default()
        });
        Ok(())
    }

    /// A hook's read, search or edit of a file in a copy: the copy's record
    /// (its overlay, journal and last touch), with the task's integration.
    pub(super) fn copy_activity(
        &mut self,
        task: &Session,
        observation: crate::provider::ClaudeActivity,
    ) -> Result<()> {
        let Some(integration) = task.integration.clone() else {
            return Ok(());
        };
        let Some(copy) = observation
            .copy
            .as_deref()
            .and_then(|c| self.running_copy(task, c))
        else {
            return Ok(());
        };
        if observation.place.is_some()
            || !matches!(observation.kind.as_str(), "read" | "search" | "edit")
        {
            return Ok(());
        }
        self.live.observe(
            &copy.id,
            &integration,
            &observation.kind,
            &observation.value,
            observation.file_id.as_deref(),
            Instant::now(),
            crate::protocol::now(),
        );
        // TP3: written with the journal's next batch.
        self.journal(crate::activity::Observation {
            session_id: copy.id,
            project_id: copy.project_id,
            at: crate::protocol::now(),
            source: integration,
            kind: observation.kind,
            value: observation.value,
            file_id: observation.file_id,
            actor_id: observation.actor_id,
            call_id: observation.call_id,
            ..Default::default()
        });
        Ok(())
    }

    /// XP8: the supervisor's `copies`: each copy still part of the task (not
    /// cleaned up), with its project's own folder and common Git folder.
    pub(super) fn copy_specs(&self, task: &str) -> Result<Vec<crate::place::CopySpec>> {
        let mut specs = Vec::new();
        for copy in crate::copies::of(&self.db.0, task)? {
            let removed = crate::workspace_cleanup_journal::fully_removed(&self.db.0, &copy.id)?;
            // A removed copy needs only its name (the brief's line): its
            // project's folder may have moved since, and isn't checked.
            let (folder, git_common_dir) = if removed {
                (String::new(), String::new())
            } else {
                let identity = crate::repository_identity::load(&self.db.0, &copy.project_id)?;
                (
                    identity.root().to_string_lossy().into_owned(),
                    identity.common().to_string_lossy().into_owned(),
                )
            };
            specs.push(crate::place::CopySpec {
                removed,
                name: self.project_name(&copy.project_id),
                folder,
                git_common_dir,
                session_id: copy.id,
                project_id: copy.project_id,
                workspace: copy.workspace,
            });
        }
        Ok(specs)
    }
}
