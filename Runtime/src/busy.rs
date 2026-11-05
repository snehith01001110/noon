//! When a terminal task looks busy (AG-R3): a task with no provider state (a
//! terminal provider, or hooks that never reported, such as Codex hooks not
//! yet trusted) that wrote in its workspace and printed to its terminal, both
//! within `WINDOW`.
//!
//! The app decided it from the map's live touches, so it showed only while the
//! project was on the canvas, and any write counted, the user's own editor save
//! included. A write counts here only while the agent is printing too: an agent
//! at work draws its progress, an idle one draws nothing while the user saves.
//! Live state only, in memory: a runtime restart interrupts every task.
use std::collections::HashMap;
use std::time::{Duration, Instant};

/// The app's `ArchitectureTouch.liveWindow`.
pub const WINDOW: Duration = Duration::from_secs(5);

#[derive(Default, Clone, Copy)]
struct Seen {
    wrote: Option<Instant>,
    printed: Option<Instant>,
}

#[derive(Default)]
pub struct Busy(HashMap<String, Seen>);

impl Busy {
    /// The workspace watcher reported a write (`workspace_watch/edit`).
    pub fn wrote(&mut self, session: &str, at: Instant) {
        self.seen(session).wrote = Some(at);
    }
    /// The task's terminal printed (every output chunk: no allocation once seen).
    pub fn printed(&mut self, session: &str, at: Instant) {
        self.seen(session).printed = Some(at);
    }
    fn seen(&mut self, session: &str) -> &mut Seen {
        if !self.0.contains_key(session) {
            self.0.insert(session.to_owned(), Seen::default());
        }
        self.0.get_mut(session).expect("inserted")
    }
    pub fn forget(&mut self, session: &str) {
        self.0.remove(session);
    }
    /// Whether the task wrote and printed within `WINDOW` of `now`.
    pub fn busy(&self, session: &str, now: Instant) -> bool {
        let recent =
            |at: Option<Instant>| at.is_some_and(|at| now.saturating_duration_since(at) < WINDOW);
        self.0
            .get(session)
            .is_some_and(|seen| recent(seen.wrote) && recent(seen.printed))
    }
    /// Of a snapshot's sessions, those running with no provider state (or
    /// still `connecting`) that look busy.
    pub fn sessions(&self, sessions: &[serde_json::Value], now: Instant) -> Vec<String> {
        sessions
            .iter()
            .filter(|s| s["state"] == "running")
            .filter(|s| s["agent_state"].is_null() || s["agent_state"] == "connecting")
            .filter_map(|s| s["id"].as_str())
            .filter(|id| self.busy(id, now))
            .map(str::to_owned)
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_write_counts_only_while_the_terminal_prints_too() {
        let t = Instant::now();
        let mut busy = Busy::default();
        busy.wrote("s", t);
        assert!(
            !busy.busy("s", t),
            "a save with nothing printed (the user's editor)"
        );
        busy.printed("s", t + Duration::from_secs(1));
        assert!(busy.busy("s", t + Duration::from_secs(2)));
        assert!(busy.busy("s", t + Duration::from_millis(4_999)));
        assert!(!busy.busy("s", t + WINDOW), "the write is past the window");
        busy.printed("o", t);
        assert!(
            !busy.busy("o", t),
            "printing alone (a prompt typed, a redraw)"
        );
        // Printed 4.5 s before the new write: still within; 5.5 s: not.
        busy.wrote("s", t + Duration::from_millis(5_500));
        assert!(busy.busy("s", t + Duration::from_millis(5_500)));
        assert!(!busy.busy("s", t + Duration::from_millis(6_000)));
        busy.forget("s");
        assert!(!busy.busy("s", t + Duration::from_millis(5_500)));
    }

    #[test]
    fn only_running_tasks_without_a_provider_state_are_listed() {
        let t = Instant::now();
        let mut busy = Busy::default();
        for id in ["terminal", "connecting", "working", "stopped"] {
            busy.wrote(id, t);
            busy.printed(id, t);
        }
        let sessions = [
            json!({"id": "terminal", "state": "running", "agent_state": null}),
            json!({"id": "connecting", "state": "running", "agent_state": "connecting"}),
            json!({"id": "working", "state": "running", "agent_state": "working"}),
            json!({"id": "stopped", "state": "stopped", "agent_state": null}),
            json!({"id": "quiet", "state": "running"}),
        ];
        assert_eq!(busy.sessions(&sessions, t), ["terminal", "connecting"]);
    }
}
