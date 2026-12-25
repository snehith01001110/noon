//! N11: a task follows its agent into another conversation. `/clear` and
//! `/resume` in Claude Code's terminal give it a new session id in the same
//! process; the hooks follow the conversation the task is in (a file beside
//! the task's hook socket), and the runtime keeps it so Resume continues it.

use anyhow::{bail, Context, Result};
use serde_json::Value;
use std::path::Path;

use crate::provider::safe_id;

/// A conversation id Noon keeps and passes to `--resume`: the hook's safe
/// characters, never a leading `-` that would read as an option (N11 review).
pub fn valid_id(id: &str) -> bool {
    safe_id(id, 128) && !id.starts_with('-')
}

/// N11: the record kind of a task's agent moving to another conversation, and
/// the file beside a Claude task's hook socket that names the conversation the
/// task is in (absent: the one it was launched with, its own id).
pub const KIND: &str = "conversation";
const FILE: &str = "conversation";
/// Beside it while the supervisor hasn't been told of the move: its source.
const UNTOLD: &str = "conversation.untold";

/// N11: the source of a root SessionStart that can move a task to another
/// conversation (never `startup`: a nested agent starts that way).
pub fn conversation_source(source: Option<&str>) -> Option<&'static str> {
    match source {
        Some("clear") => Some("clear"),
        Some("resume") => Some("resume"),
        _ => None,
    }
}

fn read_id(path: &Path) -> Option<String> {
    let text = std::fs::read_to_string(path).ok()?;
    let id = text.trim();
    valid_id(id).then(|| id.to_owned())
}

/// N11: the conversation a Claude task's hooks follow, kept beside its socket.
pub fn current_conversation(folder: &Path) -> Option<String> {
    read_id(&folder.join(FILE))
}

pub fn set_conversation(folder: &Path, id: &str) -> Result<()> {
    let temporary = folder.join(format!(".{FILE}.{}", std::process::id()));
    std::fs::write(&temporary, id)?;
    std::fs::rename(&temporary, folder.join(FILE))?;
    Ok(())
}

/// A move whose packet was lost (a full socket): the conversation the hooks follow and
/// how it began, for the next hook to tell first.
pub fn untold(folder: &Path) -> Option<(&'static str, String)> {
    let source = std::fs::read_to_string(folder.join(UNTOLD)).ok()?;
    conversation_source(Some(&source)).zip(current_conversation(folder))
}
/// The supervisor has it.
pub fn told(folder: &Path) {
    let _ = std::fs::remove_file(folder.join(UNTOLD));
}

/// N11: where the runtime keeps each Claude task's current conversation, so
/// Resume after a restart continues the one the user was in.
pub fn conversation_path(data: &Path, session: &str) -> Option<std::path::PathBuf> {
    safe_id(session, 128).then(|| data.join("conversations").join(session))
}

pub fn saved_conversation(data: &Path, session: &str) -> Option<String> {
    read_id(&conversation_path(data, session)?)
}

pub fn save_conversation(data: &Path, session: &str, id: &str) -> Result<()> {
    let path = conversation_path(data, session).context("invalid session id")?;
    if !valid_id(id) {
        bail!("invalid conversation id");
    }
    let folder = path.parent().context("no folder")?;
    std::fs::create_dir_all(folder)?;
    let temporary = folder.join(format!(".{session}.tmp"));
    std::fs::write(&temporary, id)?;
    std::fs::rename(&temporary, &path)?;
    Ok(())
}

/// N11: the conversation a Claude task moved to, and when Resume can use it.
#[derive(Default)]
pub struct Followed {
    /// The conversation the task is in; None while it is the launched one.
    pub current: Option<String>,
    /// One `/clear` started, kept at its first prompt.
    unsaved: Option<String>,
}

impl Followed {
    /// A move: what to keep for Resume now. A conversation `/resume` names
    /// exists; one `/clear` started is saved by Claude Code only once its first
    /// prompt is sent, so it is kept then (N11 review: Resume never names a
    /// conversation that doesn't exist).
    pub fn moved(&mut self, id: &str, source: &str) -> Option<String> {
        self.current = Some(id.to_owned());
        self.unsaved = (source == "clear").then(|| id.to_owned());
        self.unsaved.is_none().then(|| id.to_owned())
    }
    /// A root prompt: the cleared conversation, now kept, if one waits.
    pub fn prompted(&mut self) -> Option<String> {
        self.unsaved.take()
    }
}

/// Forgets a deleted task's conversation.
pub fn forget(data: &Path, session: &str) {
    if let Some(path) = conversation_path(data, session) {
        let _ = std::fs::remove_file(path);
    }
}

/// At start: the conversations of tasks that are gone (a supervisor may have saved one
/// just after its task was deleted), and their unfinished writes. `known`: the tasks.
pub fn sweep(data: &Path, known: &std::collections::HashSet<String>) {
    let Ok(entries) = std::fs::read_dir(data.join("conversations")) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name) = name.to_str() else { continue };
        let task = name
            .strip_prefix('.')
            .and_then(|n| n.strip_suffix(".tmp"))
            .unwrap_or(name);
        if safe_id(task, 128) && !known.contains(task) {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

/// N11: whether a hook payload belongs to the conversation the task is in
/// (None: drop it), and whether it moved the task to another one. The hooks
/// follow the one launched with the task's id until a root `/clear` or
/// `/resume` starts another in the same terminal; any other conversation (a
/// nested agent's, which starts as `startup`) is dropped.
pub fn follow(
    folder: &Path,
    launched: &str,
    value: &Value,
    event: &str,
) -> Result<Option<Option<(&'static str, String)>>> {
    let current = current_conversation(folder).unwrap_or_else(|| launched.to_owned());
    let Some(id) = value["session_id"].as_str() else {
        return Ok(None);
    };
    if id == current {
        return Ok(Some(None));
    }
    let source = (event == "SessionStart")
        .then(|| conversation_source(value["source"].as_str()))
        .flatten();
    let root = matches!(value.get("agent_id"), None | Some(Value::Null));
    match source {
        Some(source) if root && valid_id(id) => {
            // Before the move, so none is ever followed and untold without it.
            std::fs::write(folder.join(UNTOLD), source)?;
            set_conversation(folder, id)?;
            Ok(Some(Some((source, id.to_owned()))))
        }
        _ => Ok(None),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn clear_and_resume_move_the_hooks_to_the_new_conversation_and_nothing_else_does() {
        // N11: `/clear` in the task's terminal gives Claude Code a new session id.
        let folder = tempfile::tempdir().unwrap();
        let payload = |id: &str, event: &str, source: Option<&str>, agent: Option<&str>| {
            let mut value = json!({"session_id": id, "hook_event_name": event});
            if let Some(source) = source {
                value["source"] = json!(source);
            }
            if let Some(agent) = agent {
                value["agent_id"] = json!(agent);
            }
            value
        };
        let follow =
            |value: &Value, event: &str| follow(folder.path(), "task", value, event).unwrap();
        // The launched conversation, before any move.
        assert_eq!(
            follow(&payload("task", "PostToolUse", None, None), "PostToolUse"),
            Some(None)
        );
        // Another conversation's events, a nested agent's start, a subagent's
        // or a compaction's: dropped, and the task stays where it was.
        for (value, event) in [
            (payload("other", "PostToolUse", None, None), "PostToolUse"),
            (
                payload("other", "SessionStart", Some("startup"), None),
                "SessionStart",
            ),
            (
                payload("other", "SessionStart", Some("compact"), None),
                "SessionStart",
            ),
            (
                payload("other", "SessionStart", Some("clear"), Some("child")),
                "SessionStart",
            ),
            (
                payload("../x", "SessionStart", Some("clear"), None),
                "SessionStart",
            ),
            (
                payload("-x", "SessionStart", Some("clear"), None),
                "SessionStart",
            ),
        ] {
            assert_eq!(follow(&value, event), None);
        }
        assert_eq!(current_conversation(folder.path()), None);
        // `/clear`: the hooks follow the new conversation, and only it.
        assert_eq!(
            follow(
                &payload("new", "SessionStart", Some("clear"), None),
                "SessionStart"
            ),
            Some(Some(("clear", "new".to_owned())))
        );
        assert_eq!(current_conversation(folder.path()).as_deref(), Some("new"));
        assert_eq!(
            follow(
                &payload("new", "PostToolUse", None, Some("child")),
                "PostToolUse"
            ),
            Some(None)
        );
        assert_eq!(
            follow(&payload("task", "PostToolUse", None, None), "PostToolUse"),
            None
        );
        // `/resume` back to the launched one moves it back.
        assert_eq!(
            follow(
                &payload("task", "SessionStart", Some("resume"), None),
                "SessionStart"
            ),
            Some(Some(("resume", "task".to_owned())))
        );
        assert_eq!(
            follow(&payload("task", "Stop", None, None), "Stop"),
            Some(None)
        );
    }
}
