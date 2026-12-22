use super::Observer;
use crate::provider::waiting::{key, CODEX_LETTERS};

impl Observer {
    /// PN3: what the user typed into the agent's terminal: an answer settles the approval
    /// asked first (`provider::waiting`). Codex's own hook says when it was left.
    pub fn typed(&mut self, bytes: &[u8]) {
        if key(bytes, CODEX_LETTERS).is_none() {
            return;
        }
        let Some(first) = self
            .pending
            .iter()
            .min_by_key(|(_, p)| p.order)
            .map(|(key, _)| key.clone())
        else {
            return;
        };
        if let Some(pending) = self.pending.get_mut(&first) {
            pending.asked = pending.asked.saturating_sub(1);
            if pending.asked == 0 {
                self.pending.remove(&first);
            }
        }
        if self.pending.is_empty() && !self.gap && self.state == "approval" {
            self.state = "working".into();
            self.answers.answered("working");
        }
    }
}
