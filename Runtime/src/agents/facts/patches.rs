//! MG8: what each other running task changed in one file, read from its workspace
//! when an agent asks (`noon_file` with `diff`), so none goes into another's
//! workspace to look. Git runs here, unlike everywhere else in `facts`: as Changes
//! runs it, with the repository's filters, hooks and fsmonitor off, under a deadline.

use super::{encode_path, Facts, FileFacts, TaskRef};
use crate::database::Session;
use crate::review::{Change, Review};
use anyhow::{Context, Result};
use std::time::Instant;

/// At most this many tasks' changes are read for one call.
pub const MAX_PATCHES: usize = 3;

pub struct Patch {
    pub task: TaskRef,
    /// `None`: it couldn't be read (the log says why).
    pub change: Option<Change>,
}

impl Facts {
    /// The changes to the file of the tasks `file` says changed it (the newest
    /// `MAX_PATCHES`), and how many tasks were left out.
    pub fn patches(&self, file: &FileFacts, deadline: Instant) -> Result<(Vec<Patch>, usize)> {
        let mut tasks: Vec<&TaskRef> = Vec::new();
        let mut changed: Vec<_> = file.changed_by.iter().collect();
        changed.sort_by_key(|c| std::cmp::Reverse(c.observed_at));
        let changed = changed.into_iter().map(|c| &c.task);
        for task in changed.chain(file.edited_by.iter().map(|e| &e.task)) {
            if !tasks.iter().any(|t| t.session == task.session) {
                tasks.push(task);
            }
        }
        let left = tasks.len().saturating_sub(MAX_PATCHES);
        tasks.truncate(MAX_PATCHES);
        if tasks.is_empty() {
            return Ok((Vec::new(), 0));
        }
        let repository = crate::repository_identity::load_record(&self.db.0, &self.project)?;
        let (common, root) = (repository.common(), repository.root());
        let read = |session: Option<Session>| -> Result<Change> {
            let session = session.context("the task's record")?;
            Review::until(session, common, root, deadline)?.change(file.path.as_bytes())
        };
        // Each starts a dozen short Git commands: side by side, one call's time.
        let changes: Vec<Result<Change>> = std::thread::scope(|scope| {
            let running: Vec<_> = tasks
                .iter()
                .map(|task| {
                    let session = self.sessions.iter().find(|s| s.id == task.session);
                    let session = session.cloned();
                    scope.spawn(move || read(session))
                })
                .collect();
            running
                .into_iter()
                .map(|thread| thread.join().unwrap_or_else(|_| anyhow::bail!("a panic")))
                .collect()
        });
        let patches = tasks.into_iter().zip(changes).map(|(task, change)| Patch {
            task: task.clone(),
            change: change
                .map_err(|error| {
                    let file = encode_path(&file.path);
                    diag!("noon mcp: {}'s change to {file}: {error:#}", task.session)
                })
                .ok(),
        });
        Ok((patches.collect(), left))
    }
}
