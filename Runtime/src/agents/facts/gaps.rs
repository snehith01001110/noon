//! MP4: whose changes the code graph doesn't hold whole. A listing that failed or was
//! cut off leaves a task's overlay `tracking_limited` until one succeeds; an answer made
//! from the rest must say whose are missing.

use super::{Facts, TaskRef};
use crate::codegraph::{facts as graph, store::Store};
use anyhow::Result;
use serde::Serialize;

/// A task's first listing comes seconds after its agent starts, once its workspace is
/// ready: until this long after the task was made, none yet is no gap.
const FIRST_LISTING_MS: i64 = 120_000;

/// The running tasks some of whose changes Noon doesn't know.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct Gaps {
    /// This task is one of them.
    pub own: bool,
    pub others: Vec<TaskRef>,
}

impl Gaps {
    pub fn has(&self, session: &str) -> bool {
        self.others.iter().any(|t| t.session == session)
    }
}

impl Facts {
    /// Read from each running task's own row; with no code graph yet, `behind` says so.
    pub(super) fn gaps(&self, store: &Store) -> Result<Gaps> {
        let mut gaps = Gaps::default();
        let here =
            |s: &&crate::database::Session| matches!(s.state.as_str(), "running" | "stopping");
        for session in self.sessions.iter().filter(here) {
            let new = self.now - session.created_at < FIRST_LISTING_MS;
            if graph::whole(store, &session.id)?.unwrap_or(new) {
                continue;
            }
            if session.id == self.session {
                gaps.own = true;
            } else {
                gaps.others.push(self.task_ref(session));
            }
        }
        Ok(gaps)
    }
}
