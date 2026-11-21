//! Telling a task's watcher a write in its workspace is Noon's, not the agent's:
//! the user's save (ED0) and Noon's own Git (OG3). Moved out of server.rs for OG3.
use super::*;

impl Server {
    /// OG3: Noon's own Git write in a task's workspace: its files aren't the
    /// agent's edits for `hold_ms` (its deadline as it starts, the settle at its end).
    pub(super) fn own_git_write(&mut self, session: &str, hold_ms: i64) {
        if let Some(input) = self
            .runners
            .get(session)
            .filter(|r| !r.preparing)
            .and_then(|r| r.input.as_ref())
        {
            let _ = input.try_send(Control::GitWriting {
                until: protocol::now() + hold_ms,
            });
        }
    }
    /// OwnWrite: tells a task's watcher a save is the user's. Nothing to tell
    /// when the task's agent no longer runs (no watcher).
    pub(super) fn own_write(&mut self, session: &str, file_id: String, until: i64) {
        if let Some(input) = self
            .runners
            .get(session)
            .filter(|r| !r.preparing)
            .and_then(|r| r.input.as_ref())
        {
            let _ = input.try_send(Control::OwnWrite {
                path: file_id,
                until,
            });
        }
    }
}
