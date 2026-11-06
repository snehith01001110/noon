//! AC2: what Noon says to an agent, in the help's voice: short sentences,
//! agents named as the user sees them, each text bounded. Golden-tested in
//! `agents::tests`.

use super::facts::{Delta, Others, Shared, TaskRef};

/// A brief (session start, resume, compaction) is at most this long.
pub const BRIEF_CHARS: usize = 600;
/// A note (a contested file) is at most this long.
pub const NOTE_CHARS: usize = 240;
/// A prompt's delta is at most this long.
pub const DELTA_CHARS: usize = 400;
/// Live tasks a brief describes.
pub const BRIEF_TASKS: usize = 3;

/// "just now", "4 min ago", "2 h ago".
pub fn ago(now: i64, at: i64) -> String {
    let seconds = (now - at).max(0) / 1000;
    if seconds < 60 {
        "just now".into()
    } else if seconds < 3600 {
        format!("{} min ago", seconds / 60)
    } else {
        format!("{} h ago", seconds / 3600)
    }
}

fn plural(n: usize, one: &str, many: &str) -> String {
    format!("{n} {}", if n == 1 { one } else { many })
}

/// "Agent 2 (Codex, “Rename the parser”)"; a task without a title has none.
pub fn who(task: &TaskRef) -> String {
    // "the Codex task started at 10:42" names its provider already.
    let provider = !task.provider.is_empty() && !task.name.contains(&task.provider);
    match (provider, task.title.is_empty()) {
        (false, true) => task.name.clone(),
        (false, false) => format!("{} (“{}”)", task.name, task.title),
        (true, true) => format!("{} ({})", task.name, task.provider),
        (true, false) => format!("{} ({}, “{}”)", task.name, task.provider, task.title),
    }
}

/// Joins sentences while they fit in `limit` characters.
fn fit(sentences: impl IntoIterator<Item = String>, limit: usize) -> String {
    let mut out = String::new();
    for sentence in sentences {
        let next = if out.is_empty() {
            sentence.clone()
        } else {
            format!("{out} {sentence}")
        };
        if next.chars().count() > limit {
            break;
        }
        out = next;
    }
    out
}

/// The brief: the other live tasks (three at most), what this task shares
/// with them, and, when Noon's tools are declared, how to ask. `None` when
/// no other task runs.
pub fn brief(others: &Others, shared: &Shared, tools: bool, now: i64) -> Option<String> {
    let live: Vec<_> = others.tasks.iter().filter(|t| t.live).collect();
    if live.is_empty() {
        return None;
    }
    let mut sentences = vec![format!(
        "Noon: {} {} on this project{}.",
        plural(live.len(), "other task", "other tasks"),
        if live.len() == 1 { "runs" } else { "run" },
        others
            .behind
            .as_ref()
            .map(|b| format!(" ({b})"))
            .unwrap_or_default()
    )];
    for task in live.iter().take(BRIEF_TASKS) {
        let files = task.files.added + task.files.modified + task.files.deleted;
        let mut sentence = if files == 0 {
            format!("{}: no changes yet", who(&task.task))
        } else {
            match task.systems.first() {
                Some(system) => format!(
                    "{}: {} in {}",
                    who(&task.task),
                    plural(files, "file", "files"),
                    system.name
                ),
                None => format!("{}: {}", who(&task.task), plural(files, "file", "files")),
            }
        };
        if let Some(touch) = task.last_touch.as_ref().filter(|t| t.kind == "edit") {
            sentence.push_str(&format!(" (last edit {})", ago(now, touch.at)));
        }
        sentence.push('.');
        sentences.push(sentence);
    }
    for with in shared.with.iter().filter(|w| w.paths.count > 0) {
        let paths: Vec<&str> = with.paths.top.iter().take(2).map(String::as_str).collect();
        sentences.push(format!(
            "You share {} with {}: {}{}.",
            plural(with.paths.count, "file", "files"),
            with.task.name,
            paths.join(", "),
            if with.forecast.result == "conflicts" {
                " (forecast: conflicts)"
            } else {
                ""
            }
        ));
    }
    if tools {
        sentences.push(
            "Ask noon_status, noon_file or noon_find before editing files others changed.".into(),
        );
    }
    Some(fit(sentences, BRIEF_CHARS))
}

/// One sentence per change since the agent was last told; `None` when
/// nothing changed.
pub fn delta(delta: &Delta) -> Option<String> {
    let mut sentences = Vec::new();
    for task in &delta.started {
        sentences.push(format!(
            "Noon: {} ({}) started on “{}”.",
            task.name, task.provider, task.title
        ));
    }
    for task in &delta.ended {
        sentences.push(format!("Noon: {} ended.", task.name));
    }
    for shared in &delta.shared {
        sentences.push(format!(
            "Noon: you now share {} with {}.",
            shared.path, shared.with.name
        ));
    }
    for task in &delta.conflicts {
        sentences.push(format!(
            "Noon: the merge forecast with {} turned to conflicts.",
            task.name
        ));
    }
    let text = fit(sentences, DELTA_CHARS);
    (!text.is_empty()).then_some(text)
}

/// What another task did with a file, for the note.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Touch {
    pub task: TaskRef,
    /// `modified`, `added`, `deleted` or `last touched`.
    pub verb: String,
    pub at: i64,
}

/// The note on a contested file: who changed or touched it and when, and
/// whether a merge is predicted to conflict in it.
pub fn note(
    touches: &[Touch],
    conflict: bool,
    tools: bool,
    now: i64,
    behind: Option<&str>,
) -> Option<String> {
    let first = touches.first()?;
    let mut text = if touches.len() == 1 {
        format!(
            "Noon: {} {} this file {}",
            who(&first.task),
            first.verb,
            ago(now, first.at)
        )
    } else {
        let names: Vec<&str> = touches
            .iter()
            .take(2)
            .map(|t| t.task.name.as_str())
            .collect();
        let newest = touches.iter().map(|t| t.at).max().unwrap_or(first.at);
        format!(
            "Noon: {} and {} changed this file, the latest {}",
            names[0],
            names[1],
            ago(now, newest)
        )
    };
    if let Some(behind) = behind {
        text.push_str(&format!(" ({behind})"));
    }
    if conflict {
        text.push_str("; a merge is predicted to conflict in it");
    }
    text.push('.');
    if tools {
        text.push_str(" noon_file has the details.");
    }
    if text.chars().count() > NOTE_CHARS {
        // The title is what can be long: name the task without it.
        let shorter = TaskRef {
            title: String::new(),
            ..first.task.clone()
        };
        let mut touches = touches.to_vec();
        touches[0].task = shorter;
        if touches[0].task != first.task {
            return note(&touches, conflict, tools, now, behind);
        }
        text = text.chars().take(NOTE_CHARS - 1).collect::<String>() + "…";
    }
    Some(text)
}
