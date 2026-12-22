//! How a task is named to another agent: its one name in quotes (PA8), and, the
//! first time it is mentioned after it changed, the name the agent knew it by
//! (MG5): “ios-terminal-scroll” (earlier “iPhone app scrolling”).

use super::{clock, Facts, TaskRef, TITLE_CHARS};
use crate::agents::text;
use crate::database::Session;
use std::collections::BTreeMap;

/// A task's copies go by its name: heard once for all of them.
fn key_of(session: &Session) -> &str {
    session.copy_of.as_deref().unwrap_or(&session.id)
}

/// MG9: how much of an instruction's first line other agents are told.
const GOAL_CHARS: usize = 120;

/// A task's first line, at most `TITLE_CHARS` characters ("…" when cut).
/// PA8: a name can be the title an agent gave its conversation and is told to
/// other agents inside “…”, so it can't hold a line break, a control or
/// direction character, or the quotation marks Noon wraps it in.
pub fn short_title(title: &str) -> String {
    first_line(title, TITLE_CHARS)
}

fn first_line(title: &str, limit: usize) -> String {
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
    if line.chars().count() <= limit {
        return line.to_owned();
    }
    let cut: String = line.chars().take(limit - 1).collect();
    format!("{}…", cut.trim_end())
}

impl Facts {
    /// MG5: `text`, where a task it names that this agent last `heard` by another name
    /// is said to be the same one, after its first mention: “new” (earlier “old”).
    /// Every text is written, bounded and marked told by the names as they are, so
    /// this only uses the room left of `limit`; without it (or when two tasks go by
    /// that name) the old one stays heard and is said another time. `now_heard` gets
    /// the names the agent knows from now on, so one answer says it once.
    pub fn with_earlier(
        &self,
        mut text: String,
        limit: usize,
        heard: &BTreeMap<String, String>,
        now_heard: &mut BTreeMap<String, String>,
    ) -> String {
        let names: BTreeMap<&str, String> = self
            .sessions
            .iter()
            .map(|s| (key_of(s), self.task_ref(s).name))
            .collect();
        for (task, name) in &names {
            // (Another task may have been asked, word for word, what this one is called.)
            let mut named = text.match_indices(name.as_str()).map(|(at, _)| at);
            let Some(at) = named.find(|at| !text[..*at].ends_with("asked ")) else {
                continue;
            };
            let old = heard.get(*task).filter(|old| *old != name);
            if let Some(old) = old.filter(|_| !now_heard.contains_key(*task)) {
                let earlier = format!(" (earlier {old})");
                if text.chars().count() + earlier.chars().count() > limit
                    || names.values().filter(|n| *n == name).count() > 1
                {
                    continue;
                }
                text.insert_str(at + name.len(), &earlier);
            }
            now_heard.insert((*task).to_owned(), name.clone());
        }
        text
    }

    /// MG9: the first line of what the task's user asked when starting it, in quotes
    /// as a name is; `None` without one, and when the task's name is that line.
    pub fn goal(&self, session: &Session) -> Option<String> {
        let task = session
            .copy_of
            .as_deref()
            .and_then(|id| self.session(id).or_else(|| self.parents.get(id)));
        let asked = first_line(&task.unwrap_or(session).title, GOAL_CHARS);
        let name = short_title(&crate::merge_name::task_name(session, task));
        (!asked.is_empty() && asked != name).then(|| format!("“{asked}”"))
    }

    /// A task as told: its name (or when it started) and provider.
    pub fn task_ref(&self, session: &Session) -> TaskRef {
        // XP10: another task's copy goes by its task's name, wherever that task is.
        let task = session
            .copy_of
            .as_deref()
            .and_then(|id| self.session(id).or_else(|| self.parents.get(id)));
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
