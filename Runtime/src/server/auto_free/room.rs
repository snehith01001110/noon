//! MG12b: a task that can't start because its project is at the worktree limit. While
//! the user hasn't chosen when merged workspaces are freed (and was told what Noon does
//! then), Noon first frees the oldest of the project's workspaces that passes every rule
//! but the days, through the same look and commit, and creates the task's workspace
//! again. One task at a time, each once, so tasks started together each free their own;
//! only where one is enough (a project can hold more than the limit, with the user's own
//! worktrees), so nothing is freed for a task that still couldn't start. Otherwise the task fails with the limit's error, naming the workspaces that can go.

use super::*;
use crate::repository_identity::Repository;
use std::collections::VecDeque;

fn name(session: &Session) -> String {
    crate::merge_name::commit_subject(&crate::merge_name::task_name(session, None))
}

/// Whether freeing one worktree is enough, from the limit's error ("already has 20
/// worktrees, and a project can have at most 20").
fn one_is_enough(error: &str) -> bool {
    let after = |words: &str| -> Option<usize> {
        let rest = &error[error.find(words)? + words.len()..];
        let end = rest
            .find(|c: char| !c.is_ascii_digit())
            .unwrap_or(rest.len());
        rest[..end].parse().ok()
    };
    matches!((after("already has "), after("at most ")), (Some(n), Some(max)) if n == max)
}

/// The project's worktrees as Git keeps them (one folder each, its own not among them).
fn worktrees(repository: &Repository) -> usize {
    std::fs::read_dir(repository.common().join("worktrees")).map_or(0, |d| d.flatten().count())
}

/// How long a task waits for a workspace to be freed, from its turn.
const PATIENCE: Duration = Duration::from_secs(60);

/// A task at the limit.
struct Room {
    task: String,
    project: String,
    repository: Repository,
    error: String,
    /// The project's worktrees when it was turned away.
    worktrees: usize,
    /// Its turn began.
    since: Option<Instant>,
    /// The workspaces already looked at for it.
    tried: HashSet<String>,
    /// Another start changed the repository during a look, which can refuse a
    /// workspace that may go: they are looked at once more.
    disturbed: bool,
    /// One was freed: its own is being created.
    creating: bool,
}

/// The tasks at the limit, the first being served.
#[derive(Default)]
pub(in crate::server) struct Rooms(VecDeque<Room>);

impl Rooms {
    pub(in crate::server) fn holds(&self, task: &str) -> bool {
        self.0.iter().any(|r| r.task == task)
    }
    /// The task a workspace just freed in this project makes room for.
    pub(super) fn serving(&self, project: &str) -> Option<&str> {
        self.0
            .front()
            .filter(|r| !r.creating && r.project == project)
            .map(|r| r.task.as_str())
    }
    /// Those that wait with no worker of their own.
    pub(in crate::server) fn waiting(&self) -> usize {
        self.0.iter().filter(|r| !r.creating).count()
    }
}

impl Server {
    /// A task's workspace worker failed: at the limit it may wait for room, else the
    /// task fails as before.
    pub(in crate::server) fn not_created(
        &mut self,
        id: &str,
        repository: Repository,
        error: String,
    ) -> Result<()> {
        if !error.contains(crate::workspace::WORKSPACE_LIMIT) {
            return self.preparation_failed(id, error);
        }
        let session = self.db.session(id)?;
        if one_is_enough(&error)
            && self.auto_free_days().is_none()
            && self.auto_free_told()?.is_some()
            && self.auto_free.unsaved_reported
            && self.copies.task_of(id).is_none()
            && !self.auto_free.rooms.holds(id)
            && session.state == "preparing"
            && (self.auto_free.running.is_some() // it may be freeing one now
                || self
                    .finished(&self.db.sessions()?)
                    .any(|s| s.project_id == session.project_id))
        {
            self.start_times.doing(id, start_timing::Doing::Room);
            self.auto_free.rooms.0.push_back(Room {
                task: id.to_owned(),
                project: session.project_id,
                worktrees: worktrees(&repository),
                repository,
                error,
                since: None,
                tried: HashSet::new(),
                disturbed: false,
                creating: false,
            });
            return Ok(());
        }
        let error = self.with_offer(&session.project_id, error);
        self.preparation_failed(id, error)
    }

    /// The limit's error with the project's workspaces found free to go.
    fn with_offer(&self, project: &str, error: String) -> String {
        let mut names: Vec<(i64, String)> = self
            .auto_free
            .seen
            .iter()
            .filter(|(_, seen)| seen.can_free)
            .filter_map(|(id, _)| self.db.session(id).ok())
            .filter(|s| s.project_id == project && !s.archived)
            .filter(|s| !self.runners.contains_key(&s.id))
            .map(|s| (s.created_at, format!("“{}”", name(&s))))
            .collect();
        if names.is_empty() {
            return error;
        }
        names.sort();
        let more = names.len().saturating_sub(3);
        let names: Vec<String> = names.into_iter().take(3).map(|(_, name)| name).collect();
        let more = if more > 0 {
            format!(" and {more} more")
        } else {
            String::new()
        };
        format!("{error} Ready to be freed: {}{more}.", names.join(", "))
    }

    /// Serves the first task waiting for room, one step a turn.
    pub(super) fn room_tick(&mut self) -> Result<()> {
        let Some(front) = self.auto_free.rooms.0.front() else {
            return Ok(());
        };
        let task = front.task.clone();
        // Created, failed, stopped or timed out: the next one's turn.
        let done = if front.creating {
            !self.runners.get(&task).is_some_and(|r| r.preparing)
        } else {
            self.db.session(&task)?.state != "preparing"
        };
        if done {
            self.auto_free.rooms.0.pop_front();
            return Ok(());
        }
        let looking = self.auto_free.running.is_some();
        let starting = self.runners.values().any(|r| r.preparing);
        if front.creating {
            return Ok(());
        }
        let front = self.auto_free.rooms.0.front_mut().expect("a task");
        if looking {
            front.disturbed |= starting;
            return Ok(());
        }
        let late = front.since.get_or_insert_with(Instant::now).elapsed() >= PATIENCE;
        let (now, then) = (worktrees(&front.repository), front.worktrees);
        // Never beside other work on a repository, as the scheduler; a workspace
        // being created holds the project's lock.
        if !late && (starting || self.busy()) {
            return Ok(());
        }
        // Others may have come or gone since: with one more, freeing one wouldn't help;
        // with one fewer there is room already.
        if now < then && !late {
            return self.room_made();
        }
        let late = late || now > then;
        let sessions = self.db.sessions()?;
        let front = self.auto_free.rooms.0.front_mut().expect("a task");
        let project = front.project.clone();
        if std::mem::take(&mut front.disturbed) {
            front.tried.clear();
        }
        let front = self.auto_free.rooms.0.front().expect("a task");
        let mut left: Vec<&Session> = self
            .finished(&sessions)
            .filter(|s| s.project_id == project && !front.tried.contains(&s.id))
            .collect();
        // The oldest first, those a look already found free to go before the others.
        left.sort_by_key(|s| {
            let known = self.auto_free.seen.get(&s.id).is_some_and(|s| s.can_free);
            (!known, s.created_at, s.id.clone())
        });
        let next = left.first().map(|s| (*s).clone());
        // The user may have chosen meanwhile: then their days hold.
        let Some(next) = next.filter(|_| !late && self.auto_free_days().is_none()) else {
            let room = self.auto_free.rooms.0.pop_front().expect("a task");
            let error = self.with_offer(&project, room.error);
            return self.preparation_failed(&task, error);
        };
        let front = self.auto_free.rooms.0.front_mut().expect("a task");
        front.tried.insert(next.id.clone());
        self.look_into(next, true)
    }

    /// A workspace was freed for the first task waiting: its own is created again.
    pub(super) fn room_made(&mut self) -> Result<()> {
        let Some(room) = self.auto_free.rooms.0.front_mut() else {
            return Ok(());
        };
        room.creating = true;
        let (task, repository) = (room.task.clone(), room.repository.clone());
        let session = self.db.session(&task)?;
        if session.state != "preparing" {
            return Ok(()); // stopped meanwhile
        }
        self.start_times.doing(&task, start_timing::Doing::Checkout);
        match self.prepare(&session, &repository) {
            Ok(runner) => {
                self.runners.insert(task, runner);
                Ok(())
            }
            Err(error) => self.preparation_failed(&task, format!("{error:#}")),
        }
    }

    /// `session.stop` of a task that waits for room or prepares its copies. False
    /// when it does neither.
    pub(in crate::server) fn cancel_waiting(&mut self, task: &str, reason: &str) -> Result<bool> {
        let rooms = &mut self.auto_free.rooms.0;
        let at = rooms.iter().position(|r| r.task == task && !r.creating);
        // The workspace being freed was for this task: kept, if its removal hasn't begun.
        if at == Some(0) && rooms[0].since.is_some() {
            self.auto_free.called_off.store(true, Ordering::SeqCst);
        }
        let rooms = &mut self.auto_free.rooms.0;
        let waited = at.and_then(|at| rooms.remove(at)).is_some();
        if self.cancel_copies(task, reason)? {
            return Ok(true);
        }
        if waited {
            let mut session = self.db.session(task)?;
            session.state = "interrupted".into();
            session.error = Some(reason.into());
            session.attention = true;
            self.db.save_session(&session)?;
        }
        Ok(waited)
    }

    /// At shutdown, every task still waiting for room is interrupted.
    pub(in crate::server) fn interrupt_waiting(&mut self) -> Result<()> {
        let tasks: Vec<String> = self
            .auto_free
            .rooms
            .0
            .iter()
            .map(|r| r.task.clone())
            .collect();
        for task in tasks {
            self.cancel_waiting(&task, "Workspace preparation stopped during shutdown.")?;
        }
        Ok(())
    }
}
