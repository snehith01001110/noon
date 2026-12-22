//! PN3: what the agent waits for, and when the user has answered it.
//!
//! No hook says that an approval was answered: Claude Code and Codex next report the
//! tool's return, which for a long command is minutes later (a No, in Claude Code before
//! `Interrupt`, never). The
//! answer goes through this task's terminal, so the key that gives it there settles the
//! request: Return, a number or Esc (Codex takes letters too). Noon doesn't read the
//! dialog: a key meant for something else while one is open settles it early.
use super::{ClaudeObserver, HookEvent, PendingRequest, RequestKey};
use std::time::{Duration, Instant};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Key {
    /// Return, or a choice by its number or letter.
    Choice,
    /// Esc or Ctrl-C.
    Leave,
}

/// Codex's letters in its approval dialog: yes, for the session, for the prefix, no.
pub const CODEX_LETTERS: &[u8] = b"yapdn";

/// The answer a write to the terminal gives, if it is one. Never a paste, an arrow, a
/// mouse or focus report, nor a new line in a text (Alt- or Shift-Return).
pub fn key(bytes: &[u8], letters: &[u8]) -> Option<Key> {
    match bytes {
        b"\x1b" | b"\x03" | b"\x1b[27u" | b"\x1b[27;1u" | b"\x1b[99;5u" => Some(Key::Leave),
        b"\x1b[13u" | b"\x1b[13;1u" => Some(Key::Choice),
        [one] if (b'1'..=b'9').contains(one) || letters.contains(one) => Some(Key::Choice),
        // Text and its Return may arrive together.
        _ if !bytes.contains(&0x1b) && bytes.contains(&b'\r') => Some(Key::Choice),
        _ => None,
    }
}

/// Hooks that only newer versions of Claude Code know (`tools::newer_hooks`): an older one
/// warns the user of a name it doesn't.
#[derive(Clone, Copy, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct NewerHooks {
    pub batches: bool,
    pub interrupts: bool,
}
#[cfg(test)]
impl NewerHooks {
    pub const ALL: Self = Self {
        batches: true,
        interrupts: true,
    };
}

/// The answers given, and what they changed until the next poll.
#[derive(Default)]
pub struct Answers {
    asked: u64,
    state: Option<String>,
    last: Option<Instant>,
    /// No hook has come since the answer.
    unconfirmed: bool,
    /// The main agent is in a turn, and a prompt came during it: Claude Code keeps that
    /// one, tells of it once, and sends it itself when the turn is interrupted.
    turn: bool,
    queued: bool,
    /// The requests keys settled, until a hook of theirs says so. Two hooks sent at once
    /// can arrive in the other order than their dialogs show: then it was another's.
    guessed: Vec<(RequestKey, PendingRequest)>,
}
impl Answers {
    pub(super) fn request(&mut self, state: &'static str) -> PendingRequest {
        self.asked += 1;
        PendingRequest {
            state,
            candidates: Default::default(),
            order: self.asked,
            asked: 0,
        }
    }
    /// Which request came first (Codex's are its own type).
    pub fn order(&mut self) -> u64 {
        self.asked += 1;
        self.asked
    }
    pub fn answered(&mut self, state: &str) {
        self.state = Some(state.into());
        self.last = Some(Instant::now());
        self.unconfirmed = true;
    }
    /// The main agent reported something else: it took the answer and went on.
    pub fn went_on(&mut self) {
        self.unconfirmed = false;
    }
    pub fn unconfirmed(&self) -> bool {
        self.unconfirmed
    }
    /// The state an answer left, once.
    pub fn state(&mut self) -> std::option::IntoIter<String> {
        self.state.take().into_iter()
    }
    /// A hook sent before the answer can arrive just after it.
    pub fn just_now(&self) -> bool {
        self.last
            .is_some_and(|at| at.elapsed() < Duration::from_secs(2))
    }
}

impl ClaudeObserver {
    /// What the user typed into the agent's terminal.
    pub fn typed(&mut self, bytes: &[u8]) {
        let Some(key) = key(bytes, b"") else {
            return;
        };
        // Claude Code shows one dialog at a time, the oldest first. A question's own hook
        // says when it's answered, but in older versions not that the user left it.
        let Some(first) = self
            .pending
            .iter()
            .filter(|(_, p)| p.state == "approval" || key == Key::Leave)
            .min_by_key(|(_, p)| p.order)
            .map(|(k, _)| k.clone())
        else {
            return;
        };
        let root = first.actor().is_empty();
        let before = self.state.clone();
        if key == Key::Leave && root {
            self.left();
        } else if let Some(pending) = self.pending.get_mut(&first) {
            pending.asked = pending.asked.saturating_sub(1);
            if pending.asked == 0 {
                if let Some(settled) = self.pending.remove(&first) {
                    self.answers.guessed.push((first, settled));
                }
            }
            self.state = "working".into();
        }
        self.keep_waiting();
        if self.state != before {
            self.answers.answered(&self.state);
        }
    }

    /// The main agent's turn ended at the user's word, with all it asked. A background
    /// agent goes on, and may still ask.
    pub(super) fn left(&mut self) {
        self.pending.retain(|key, _| !key.actor().is_empty());
        self.active_tools.retain(|(actor, _), _| !actor.is_empty());
        self.answers.went_on();
        self.answers.guessed.clear();
        if self.pending.is_empty() {
            self.untracked_attention = None;
            self.tracking_gap = false;
        }
        // Nothing says whether a background agent still runs: one that does shows itself
        // with its next tool (`after_hook`).
        self.background = !self.pending.is_empty();
        self.state = "ready".into();
    }

    pub(super) fn interrupted(&mut self) {
        self.left();
        self.answers.turn = std::mem::take(&mut self.answers.queued);
        if self.answers.turn {
            self.state = "working".into();
        }
    }

    fn approvals(&self) -> usize {
        self.pending
            .values()
            .filter(|p| p.state == "approval")
            .count()
    }

    /// Before a hook changes the state: how many approvals are open, for `after_hook`.
    pub(super) fn before_hook(&mut self, event: &HookEvent) -> usize {
        let answers = &mut self.answers;
        if event.actor.is_empty() {
            match event.event.as_str() {
                "idle_prompt" | "permission_prompt" => {}
                "UserPromptSubmit" => {
                    answers.queued = answers.turn;
                    answers.turn = true;
                    answers.guessed.clear();
                }
                "Stop" | "StopFailure" => {
                    answers.turn = false;
                    answers.queued = false;
                    answers.guessed.clear();
                }
                // Claude Code gives the agent what was queued with a tool's result.
                "PostToolBatch" => answers.queued = false,
                _ => {}
            }
            if !matches!(event.event.as_str(), "idle_prompt" | "permission_prompt") {
                answers.went_on();
            }
        }
        if let ("PostToolUse" | "PostToolUseFailure" | "PostToolBatch", Some(id)) =
            (event.event.as_str(), &event.call_id)
        {
            let call = RequestKey::Call(event.actor.clone(), id.clone());
            let tool = RequestKey::Tool(event.actor.clone(), event.tool.clone());
            answers.guessed.retain_mut(|(key, settled)| {
                let its = *key == tool && settled.candidates.remove(id);
                *key != call && !(its && settled.candidates.is_empty())
            });
        }
        self.approvals()
    }

    pub(super) fn after_hook(&mut self, event: &HookEvent, approvals: usize) {
        match event.event.as_str() {
            // One went on that no key had settled: the key was for its dialog, and the one
            // it settled is still open.
            "PostToolUse" | "PostToolUseFailure" | "PostToolBatch"
                if self.approvals() < approvals =>
            {
                if let Some((key, settled)) = self.answers.guessed.pop() {
                    self.pending.entry(key).or_insert(settled);
                }
            }
            // At work after all: the main agent, or one in the background.
            "PreToolUse" if self.state == "ready" => {
                self.background |= !event.actor.is_empty();
                self.state = "working".into();
            }
            _ => {}
        }
    }

    /// Whatever else happened, a failed turn and a request still open are what the task says.
    pub(super) fn keep_waiting(&mut self) {
        if self.failed_turn {
            // Delayed tool/idle hooks must not revive a failed turn. The PTY
            // stays available; only a new root prompt clears the failure.
            self.state = "error".into();
        } else if self.untracked_attention == Some("approval")
            || self
                .pending
                .values()
                .any(|request| request.state == "approval")
        {
            self.state = "approval".into();
        } else if !self.pending.is_empty() || self.untracked_attention.is_some() {
            self.state = "input".into();
        }
    }
    pub(super) fn overflow_attention(&mut self, state: &'static str) {
        self.tracking_gap = true;
        self.untracked_attention = Some(
            if self.untracked_attention == Some("approval") || state == "approval" {
                "approval"
            } else {
                "input"
            },
        );
        self.state = if self.untracked_attention == Some("approval")
            || self.pending.values().any(|p| p.state == "approval")
        {
            "approval"
        } else {
            "input"
        }
        .into();
    }
}

#[cfg(test)]
mod tests {
    use super::super::tests::tool_event;
    use super::super::Update;
    use super::*;
    use std::path::Path;

    fn observer(events: &[(&str, &str, Option<&str>, &str)]) -> ClaudeObserver {
        let mut o = ClaudeObserver::new(
            "fixture",
            Path::new("/fixture"),
            crate::provider::waiting::NewerHooks::ALL,
        )
        .unwrap();
        o.reduce(tool_event("UserPromptSubmit", "", None, ""));
        for (event, tool, call, actor) in events {
            o.reduce(tool_event(event, tool, *call, actor));
        }
        o
    }
    fn told(o: &mut ClaudeObserver) -> Vec<String> {
        o.poll()
            .into_iter()
            .filter_map(|u| match u {
                Update::State(state) => Some(state),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn only_a_key_that_answers_a_dialog_is_an_answer() {
        for bytes in [&b"\r"[..], b"1", b"9", b"ok\r", b"\x1b[13u"] {
            assert_eq!(key(bytes, b""), Some(Key::Choice), "{bytes:?}");
        }
        for bytes in [&b"\x1b"[..], b"\x03", b"\x1b[27u"] {
            assert_eq!(key(bytes, b""), Some(Key::Leave), "{bytes:?}");
        }
        for bytes in [
            &b""[..],
            b"0",
            b"y",
            b"12",
            b"text",
            b"\t",
            b"\n",
            b"\x1b[A",                 // an arrow
            b"\x1b\r",                 // a new line in a text
            b"\x1b[13;2u",             // the same, with Shift
            b"\x1b[I",                 // the window in front
            b"\x1b[<0;12;9M",          // a click
            b"\x1b[200~a\rb\x1b[201~", // a paste
        ] {
            assert_eq!(key(bytes, b""), None, "{bytes:?}");
        }
        assert_eq!(key(b"y", CODEX_LETTERS), Some(Key::Choice));
        assert_eq!(key(b"x", CODEX_LETTERS), None);
    }

    #[test]
    fn an_approved_command_is_at_work_from_the_answer_on() {
        let mut o = observer(&[
            ("PreToolUse", "Bash", Some("a"), ""),
            ("PermissionRequest", "Bash", None, ""),
        ]);
        o.typed(b"\x1b[B");
        assert_eq!(o.state, "approval", "still choosing");
        o.typed(b"1");
        assert_eq!(told(&mut o), ["working"]);
        assert!(told(&mut o).is_empty(), "said once");
        // The notice of the dialog, sent just before the answer.
        o.reduce(tool_event("permission_prompt", "", None, ""));
        assert_eq!(o.state, "working");
        // Its return changes nothing; the next request counts again.
        o.reduce(tool_event("PostToolUse", "Bash", Some("a"), ""));
        o.reduce(tool_event("PreToolUse", "Bash", Some("b"), ""));
        o.reduce(tool_event("PermissionRequest", "Bash", None, ""));
        assert_eq!(o.state, "approval");
        // A background agent's: its notice, seconds later, names no agent.
        let mut o = observer(&[
            ("PreToolUse", "Bash", Some("a"), "child"),
            ("PermissionRequest", "Bash", None, "child"),
            ("permission_prompt", "", None, ""),
        ]);
        o.typed(b"1");
        assert_eq!(o.state, "working");
        // Typing while nothing is asked answers nothing.
        let mut o = observer(&[("PreToolUse", "Bash", Some("a"), "")]);
        o.typed(b"\r");
        o.reduce(tool_event("PermissionRequest", "Bash", None, ""));
        assert_eq!(o.state, "approval");
    }

    #[test]
    fn each_answer_settles_the_request_asked_first() {
        let mut o = observer(&[
            ("PreToolUse", "Bash", Some("a"), ""),
            ("PreToolUse", "Bash", Some("b"), ""),
            ("PreToolUse", "Agent", Some("c"), ""),
            ("PermissionRequest", "Bash", None, ""),
            ("PermissionRequest", "Bash", None, ""),
            ("PermissionRequest", "Write", None, "child"),
        ]);
        for left in ["approval", "approval", "working"] {
            assert_eq!(o.state, "approval");
            o.typed(b"\r");
            assert_eq!(o.state, left);
        }
        // Two hooks that arrived in the other order than their dialogs: b's was answered.
        let mut o = observer(&[
            ("PreToolUse", "Read", Some("a"), "one"),
            ("PreToolUse", "Read", Some("b"), "two"),
            ("PermissionRequest", "Read", None, "one"),
            ("PermissionRequest", "Read", None, "two"),
        ]);
        o.typed(b"1");
        assert_eq!(o.state, "approval");
        o.reduce(tool_event("PostToolUse", "Read", Some("b"), "two"));
        assert_eq!(o.state, "approval", "one's dialog is open");
        o.typed(b"1");
        assert_eq!(o.state, "working");
        o.reduce(tool_event("PostToolUse", "Read", Some("a"), "one"));
        assert_eq!(o.state, "working");
        assert!(o.pending.is_empty() && o.answers.guessed.is_empty());
        // A question's answer isn't guessed: its own hook says so.
        let mut o = observer(&[("PreToolUse", "AskUserQuestion", Some("q"), "")]);
        o.typed(b"\r");
        o.typed(b"2");
        assert_eq!(o.state, "input");
        assert!(told(&mut o).is_empty());
    }

    #[test]
    fn leaving_a_dialog_ends_the_main_agents_turn_only() {
        for tool in ["Bash", "AskUserQuestion"] {
            let mut o = observer(&[
                ("PreToolUse", tool, Some("a"), ""),
                ("PermissionRequest", tool, None, ""),
            ]);
            o.typed(b"\x1b");
            assert_eq!(told(&mut o), ["ready"], "{tool}");
        }
        // A background agent still asks; then its dialog is left too.
        let mut o = observer(&[
            ("PermissionRequest", "Bash", None, ""),
            ("PermissionRequest", "Write", None, "child"),
        ]);
        o.typed(b"\x03");
        assert_eq!(o.state, "approval");
        o.typed(b"\x1b");
        assert_eq!(o.state, "working");
        // With "No", the hook says that the turn is over.
        let mut o = observer(&[("PermissionRequest", "Bash", None, "")]);
        o.typed(b"4");
        assert_eq!(o.state, "working");
        o.reduce(tool_event("Interrupt", "", None, ""));
        assert_eq!(o.state, "ready");
        // Before 2.1.335 there's none: idle after the answer says it.
        let mut o = observer(&[("PermissionRequest", "Bash", None, "")]);
        o.typed(b"4");
        o.reduce(tool_event("idle_prompt", "", None, ""));
        assert_eq!(o.state, "ready");
        // Not once the agent went on.
        let mut o = observer(&[
            ("PreToolUse", "Bash", Some("a"), ""),
            ("PermissionRequest", "Bash", None, ""),
        ]);
        o.typed(b"1");
        o.reduce(tool_event("PostToolUse", "Bash", Some("a"), ""));
        o.reduce(tool_event("idle_prompt", "", None, ""));
        assert_eq!(o.state, "working");
        // A prompt queued during the turn is sent once it's left.
        let mut o = observer(&[
            ("PreToolUse", "Bash", Some("a"), ""),
            ("UserPromptSubmit", "", None, ""),
            ("PostToolUseFailure", "Bash", Some("a"), ""),
            ("Interrupt", "", None, ""),
        ]);
        assert_eq!(o.state, "working");
        o.reduce(tool_event("Interrupt", "", None, ""));
        assert_eq!(o.state, "ready", "that one too");
        // Taken in with a tool's result, it isn't queued any more.
        let mut o = observer(&[
            ("PreToolUse", "Bash", Some("a"), ""),
            ("UserPromptSubmit", "", None, ""),
            ("PostToolUse", "Bash", Some("a"), ""),
            ("PostToolBatch", "Bash", Some("a"), ""),
            ("Interrupt", "", None, ""),
        ]);
        assert_eq!(o.state, "ready");
        // An agent still at work in the background shows itself.
        o.reduce(tool_event("PreToolUse", "Read", Some("b"), "child"));
        assert_eq!(o.state, "working");
        // One that ended before, and woke the main agent, doesn't hold it.
        let mut o = observer(&[]);
        o.reduce(HookEvent {
            background: 1,
            ..tool_event("Stop", "", None, "")
        });
        o.reduce(tool_event("UserPromptSubmit", "", None, ""));
        o.reduce(tool_event("Interrupt", "", None, ""));
        assert_eq!(o.state, "ready");
        // A failed turn stays failed.
        let mut o = observer(&[("PermissionRequest", "Bash", None, "")]);
        o.reduce(HookEvent {
            call_id: None,
            ..tool_event("StopFailure", "", None, "")
        });
        o.typed(b"\x1b");
        assert_eq!(o.state, "error");
    }
}
