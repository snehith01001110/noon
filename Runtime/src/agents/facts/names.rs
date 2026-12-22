//! How a task is named to another agent: its one name in quotes (PA8), and, the
//! first time it is mentioned after it changed, the name the agent knew it by
//! (MG5): “ios-terminal-scroll” (earlier “iPhone app scrolling”).

use super::{clock, Facts, TaskRef, TITLE_CHARS};
use crate::agents::text;
use crate::database::Session;
use std::collections::BTreeMap;

/// Between a task's name and the one it had. A name can't hold `”`, so this can't
/// come from a title.
const EARLIER: &str = " (earlier ";

/// A name as `task_ref` gives it, without the earlier one.
pub fn plain(name: &str) -> &str {
    if let Some(rest) = name.strip_prefix('“') {
        if let Some(end) = rest.find('”') {
            return &name[.."“".len() + end + "”".len()];
        }
    }
    name.split(EARLIER).next().unwrap_or(name)
}

/// MG5: `text` with each earlier name said only the first time.
pub fn earlier_once(text: &str, said: &mut std::collections::BTreeSet<String>) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find(&format!("”{EARLIER}")) {
        let name = rest[..at].rfind('“').unwrap_or(at);
        let start = at + "”".len();
        let old = start + EARLIER.len();
        // `“old”)`, or a name with no quotes ("the Codex task started at 10:42)").
        let end = match rest[old..].strip_prefix('“') {
            Some(quoted) => quoted.find("”)").map(|n| old + "“".len() + n + "”)".len()),
            None => rest[old..].find(')').map(|n| old + n + 1),
        };
        let Some(end) = end else {
            break;
        };
        let first = said.insert(rest[name..end].to_owned());
        out.push_str(&rest[..if first { end } else { start }]);
        rest = &rest[end..];
    }
    out.push_str(rest);
    out
}

/// A task's copies go by its name: heard once for all of them.
fn key_of(session: &Session) -> &str {
    session.copy_of.as_deref().unwrap_or(&session.id)
}

/// A task's first line, at most `TITLE_CHARS` characters ("…" when cut).
/// PA8: a name can be the title an agent gave its conversation and is told to
/// other agents inside “…”, so it can't hold a line break, a control or
/// direction character, or the quotation marks Noon wraps it in.
pub fn short_title(title: &str) -> String {
    let first = title
        .split(text::is_line_break)
        .map(str::trim)
        .find(|l| !l.is_empty())
        .unwrap_or("");
    let line: String = text::clean(first)
        .chars()
        .map(|c| if matches!(c, '“' | '”') { '"' } else { c })
        .collect();
    let line = line.as_str();
    if line.chars().count() <= TITLE_CHARS {
        return line.to_owned();
    }
    let cut: String = line.chars().take(TITLE_CHARS - 1).collect();
    format!("{}…", cut.trim_end())
}

impl Facts {
    /// MG5: the names this agent last heard each task by, from its `told.json`.
    pub fn with_heard(mut self, names: BTreeMap<String, String>) -> Self {
        self.heard = names;
        self
    }

    /// MG5: the tasks named in `texts`, each by the name it now goes by. A task
    /// whose earlier name was cut to fit isn't among them: it is said another time.
    pub fn named_in(&self, texts: &str) -> Vec<(String, String)> {
        self.sessions
            .iter()
            .map(|s| (key_of(s), self.task_ref(s).name))
            .filter(|(_, name)| texts.contains(name.as_str()))
            .map(|(key, name)| (key.to_owned(), plain(&name).to_owned()))
            .collect()
    }

    /// A task as told: its name (or when it started) and provider.
    pub fn task_ref(&self, session: &Session) -> TaskRef {
        // XP10: another task's copy goes by its task's name.
        let task = session.copy_of.as_deref().and_then(|id| self.session(id));
        let title = short_title(&crate::merge_name::task_name(session, task));
        let name = if title.is_empty() {
            format!(
                "the {} task started at {}",
                session.provider,
                clock(session.created_at)
            )
        } else {
            format!("“{title}”")
        };
        // MG5: one it has heard by another name.
        let name = match self.heard.get(key_of(session)) {
            Some(old) if *old != name => format!("{name}{EARLIER}{old})"),
            _ => name,
        };
        TaskRef {
            session: session.id.clone(),
            name,
            provider: session.provider.clone(),
        }
    }

    pub(super) fn task_ref_of(&self, id: &str) -> TaskRef {
        match self.session(id) {
            Some(session) => self.task_ref(session),
            None => TaskRef {
                session: id.to_owned(),
                name: "a removed task".into(),
                provider: String::new(),
            },
        }
    }
}
