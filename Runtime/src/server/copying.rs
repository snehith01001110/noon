//! XP6: preparing a task's copies of other projects (`crate::copies`). The
//! task's own workspace first, as today; then each copy in `also` order, one at a
//! time, through the same worker (`prepare`: its owner intent, its project's
//! lock, 45 s once locked, the 10-minute queue), never holding two locks; on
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
            let id = uuid::Uuid::parse_str(&item.id)?.to_string();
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
                uuid::Uuid::parse_str(&item.id).is_ok_and(|id| id.to_string() == copy.id)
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
    /// copy (or the task's agent) follows; a task with copies prepares them
    /// first; any other task launches as before.
    pub(super) fn workspace_prepared(
        &mut self,
        id: &str,
        identity: crate::repository_identity::Repository,
        worktree: crate::repository_identity::Worktree,
        owner_intent: iso_code::restricted::OwnerIntent,
    ) -> Result<()> {
        if let Some(task) = self.copies.task_of.remove(id) {
            self.prove_prepared(id, &identity, &worktree, &owner_intent)?;
            return self.next_copy(&task);
        }
        if self.copies.pending.contains_key(id) {
            // Bound and saved now, so a copy that fails leaves it inspectable.
            let (session, owner_record) =
                self.prove_prepared(id, &identity, &worktree, &owner_intent)?;
            if let Some(pending) = self.copies.pending.get_mut(id) {
                pending.launch = Some((session, identity, worktree, owner_intent, owner_record));
            }
            return self.next_copy(id);
        }
        self.launch(id, identity, worktree, owner_intent)
    }

    /// Prepares the task's next copy, or launches the task after the last.
    fn next_copy(&mut self, task: &str) -> Result<()> {
        let pending = self
            .copies
            .pending
            .get_mut(task)
            .context("A task's copies are no longer being prepared")?;
        if let Some((copy, identity)) = pending.queue.pop_front() {
            self.copies.task_of.insert(copy.id.clone(), task.to_owned());
            let runner = match self.prepare(&copy, &identity) {
                Ok(runner) => runner,
                Err(error) => return self.preparation_failed(&copy.id, format!("{error:#}")),
            };
            self.runners.insert(copy.id.clone(), runner);
            return Ok(());
        }
        let pending = self.copies.pending.remove(task).expect("pending");
        let (_, identity, worktree, owner_intent, owner_record) = pending
            .launch
            .context("The task's own workspace wasn't prepared")?;
        // The task's record now (its copies saved their own meanwhile).
        let session = self.db.session(task)?;
        self.supervise(
            &session,
            identity,
            worktree,
            owner_intent,
            owner_record,
            false,
        )
    }

    /// A workspace's preparation failed (or timed out): a copy's fails its task,
    /// naming the project ("Couldn't prepare backend: …"); every workspace
    /// already created is kept and no agent starts.
    pub(super) fn preparation_failed(&mut self, id: &str, error: String) -> Result<()> {
        if let Some(task) = self.copies.task_of.remove(id) {
            self.reap(id);
            let mut copy = self.db.session(id)?;
            if copy.state == "preparing" {
                copy.state = "failed".into();
                copy.error = Some(error.clone());
                self.db.save_session(&copy)?;
            }
            self.copies.pending.remove(&task);
            let name = self.project_name(&copy.project_id);
            return self.fail(&task, format!("Couldn't prepare {name}: {error}"));
        }
        self.copies.pending.remove(id);
        self.fail(id, error)
    }

    fn project_name(&self, project: &str) -> String {
        self.db
            .0
            .query_row("SELECT name FROM projects WHERE id=?1", [project], |r| {
                r.get(0)
            })
            .unwrap_or_else(|_| "another project".into())
    }

    /// Requests only a task's own process takes refuse a copy.
    pub(super) fn refuse_copy(&self, id: &str) -> Result<()> {
        if self.copies.task_of(id).is_some()
            || self
                .db
                .session(id)
                .is_ok_and(|s| crate::copies::is_copy(&s))
        {
            bail!("{}", crate::copies::NOT_THE_TASK);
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
            if running {
                self.live.start(
                    &copy.id,
                    &copy.project_id,
                    PathBuf::from(&copy.workspace),
                    Instant::now(),
                    crate::protocol::now(),
                );
            } else {
                self.live.stop(&copy.id);
            }
        }
        Ok(())
    }
}
