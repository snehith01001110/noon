//! MP4: whose changes the code graph doesn't hold whole. A listing that failed or was
//! cut off leaves a task's overlay `tracking_limited` until one succeeds; an answer made
//! from the rest must say whose are missing.

use super::{Facts, TaskRef};
use crate::codegraph::{facts as graph, store::Store};
use anyhow::Result;
use serde::Serialize;

/// The running tasks some of whose changes Noon doesn't know.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct Gaps {
    /// This task is one of them.
    pub own: bool,
    pub others: Vec<TaskRef>,
}

impl Gaps {
    pub fn is_empty(&self) -> bool {
        !self.own && self.others.is_empty()
    }
    pub fn has(&self, session: &str) -> bool {
        self.others.iter().any(|t| t.session == session)
    }
}

impl Facts {
    /// Read from each running task's own row; with no code graph yet, `behind` says so.
    pub(super) fn gaps(&self, store: &Store) -> Result<Gaps> {
        let mut gaps = Gaps::default();
        for session in self.sessions.iter().filter(|s| s.state == "running") {
            if graph::whole(store, &session.id)? {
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
