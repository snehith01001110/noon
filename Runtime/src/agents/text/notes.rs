//! The one-line notes on a file (moved out of `text.rs` whole, MG6).

use super::{ago, who, NOTE_CHARS};
use crate::agents::facts::{Merged, TaskRef};

/// MG5: a path in at most `limit` characters, cut from the left at a folder where
/// one fits: "…/AtlasCore/Protocol.swift".
pub fn short_path(path: &str, limit: usize) -> String {
    let length = path.chars().count();
    if length <= limit {
        return path.to_owned();
    }
    let tail: String = path.chars().skip(length + 1 - limit).collect();
    match tail.find('/') {
        Some(at) if at + 1 < tail.len() => format!("…{}", &tail[at..]),
        _ => format!("…{tail}"),
    }
}

/// The file a note is about, at most this long.
const NOTE_PATH: usize = 80;

/// PA1: the note on reading or editing a file a merge changed after this
/// task's copy was made, once per file per merge.
pub fn merge_note(merged: &Merged, path: &str, now: i64) -> String {
    let by = match &merged.task {
        Some(task) => format!("{}, merged", task.name),
        None => "new commits,".to_owned(),
    };
    let text = format!(
        "Noon: {} changed this file after your copy was made ({by} {}); your copy has the old version. \
         git diff HEAD...{} -- {path} shows it. It is final: don't redo or undo it.",
        merged.branch,
        ago(now, merged.at),
        merged.branch
    );
    if text.chars().count() <= NOTE_CHARS {
        return text;
    }
    let text = format!(
        "Noon: {} changed {} after your copy was made; your copy has the old version. \
         git diff HEAD...{} shows it. It is final: don't redo or undo it.",
        merged.branch,
        short_path(path, NOTE_PATH),
        merged.branch
    );
    if text.chars().count() <= NOTE_CHARS {
        return text;
    }
    text.chars().take(NOTE_CHARS - 1).collect::<String>() + "…"
}

/// What another task did with a file, for the note.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Touch {
    pub task: TaskRef,
    /// `modified`, `added`, `deleted` or `last touched`.
    pub verb: String,
    pub at: i64,
}

/// The note on a contested file (`named`: one a command names, MG6): who changed or
/// touched it and when, and whether a merge is predicted to conflict in it. The first
/// form that fits
/// `NOTE_CHARS`: the file's path shorter, then the task by its provider only.
pub fn note(
    path: &str,
    named: bool,
    touches: &[Touch],
    conflict: bool,
    tools: bool,
    now: i64,
    behind: Option<&str>,
) -> Option<String> {
    let first = &touches.first()?.task;
    let provider = if first.provider.is_empty() {
        "another task".into()
    } else {
        format!("another {} task", first.provider)
    };
    let mut text = String::new();
    for (name, limit) in [
        (first.name.as_str(), NOTE_PATH),
        (&first.name, NOTE_PATH / 2),
        (&provider, NOTE_PATH),
        (&provider, NOTE_PATH / 2),
    ] {
        let task = TaskRef {
            name: name.to_owned(),
            ..first.clone()
        };
        text = note_of(
            &short_path(path, limit),
            named,
            &task,
            touches,
            conflict,
            tools,
            now,
            behind,
        );
        if text.chars().count() <= NOTE_CHARS {
            return Some(text);
        }
    }
    Some(text.chars().take(NOTE_CHARS - 1).collect::<String>() + "…")
}

/// One form of `note`, its first task named as `task` is.
#[allow(clippy::too_many_arguments)]
fn note_of(
    path: &str,
    named: bool,
    task: &TaskRef,
    touches: &[Touch],
    conflict: bool,
    tools: bool,
    now: i64,
    behind: Option<&str>,
) -> String {
    // MG6: a command that names the file may only read it.
    let (lead, path) = if named {
        (format!("your command names {path}, which "), String::new())
    } else {
        (String::new(), format!(" {path}"))
    };
    let mut text = match touches {
        [_, second, ..] => {
            let newest = touches.iter().map(|t| t.at).max().unwrap_or(second.at);
            format!(
                "Noon: {lead}{} and {} changed{path}, the latest {}",
                task.name,
                second.task.name,
                ago(now, newest)
            )
        }
        _ => {
            let (verb, at) = touches.first().map_or(("", now), |t| (&t.verb, t.at));
            format!("Noon: {lead}{} {verb}{path} {}", who(task), ago(now, at))
        }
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
    text
}

/// XP10: the one note when the agent edits a project's own folder (from the
/// place XP4 records): with a copy of that project, where the copy is; `own`
/// when that copy is the task's own workspace.
pub fn original_folder(path: &str, project: &str, copy: Option<&str>, own: bool) -> String {
    let file = short_path(path, NOTE_PATH);
    match copy {
        Some(copy) if copy.chars().count() + project.chars().count() <= 320 => format!(
            "Noon: {file} is in {project}'s original folder. Your copy is at {copy}; changes here aren't reviewed or merged with this task."
        ),
        // A path too long for the 600 characters: where the agent started, or
        // the environment that names the task's copies.
        Some(_) if own => format!(
            "Noon: {file} is in {project}'s original folder. Your copy is the workspace you started in; changes here aren't reviewed or merged with this task."
        ),
        Some(_) => format!(
            "Noon: {file} is in {project}'s original folder. Your copy's path is in the ATLAS_TASK_COPIES environment variable; changes here aren't reviewed or merged with this task."
        ),
        None => format!(
            "Noon: {file} is in {project}, which this task has no copy of; the change lands in its folder directly."
        ),
    }
}
