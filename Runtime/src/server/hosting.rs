//! SH1: what a listening runtime (a host's) decides about itself: whether it
//! is idle, when it exits, and what a `shutdown {if_idle}` refuses.

use super::{Request, Server};
use serde_json::{json, Value};

impl Server {
    /// What still runs: tasks being prepared, running or stopping, merges,
    /// writes, repository operations, inspections, cleanups and setups (FD2).
    pub(super) fn busy_work(&self) -> usize {
        let operations = self.repository_operations.values();
        self.runners.len()
            + self.reaping.iter().filter(|r| !r.is_finished()).count()
            + usize::from(self.merging)
            + self.git_writes.len()
            + self.file_writes.len()
            + operations
                .filter(|o| o.thread.as_ref().is_some_and(|t| !t.is_finished()))
                .count()
            + self.inspections.len()
            + self.reconciling.len()
            + self.setups.running()
            + self.auto_free.rooms.waiting()
    }

    /// `shutdown {"if_idle": true}` while something runs: the reply that
    /// stops nothing.
    pub(super) fn refused_shutdown(&self, request: &Request) -> Option<Value> {
        let asked =
            request.method == "shutdown" && request.params["if_idle"].as_bool() == Some(true);
        let busy = self.busy_work();
        // T1: the user's terminals don't keep a helper running by themselves
        // (`idle_exit_due`), but a shutdown asked "if idle" leaves them alone.
        let terminals = self.terminals.shells.running();
        if !asked {
            None
        } else if busy > 0 {
            Some(json!({"stopped": false, "reason": "tasks_running", "count": busy}))
        } else if terminals > 0 {
            Some(json!({"stopped": false, "reason": "terminals_running", "count": terminals}))
        } else {
            None
        }
    }

    /// A listening runtime with no client for its idle time and nothing
    /// running exits.
    pub(super) fn idle_exit_due(&self, clients: Option<&crate::listen::Clients>) -> bool {
        // `close_idle` last: it admits nobody after it, so no request arrives
        // that the exit would drop.
        let due = clients.is_some_and(|clients| {
            self.busy_work() == 0 && clients.close_idle(crate::listen::idle_exit())
        });
        if due {
            diag!("no client and nothing running; exiting");
        }
        due
    }
}
