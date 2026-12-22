//! What a hook payload is about: the `Moment` it stands for, its paths made
//! relative to the task's workspace (moved out of `hooks.rs` whole, MG1).

use super::Moment;
use serde_json::Value;
use std::path::{Component, Path, PathBuf};

/// A payload's path as a repository-relative path inside `workspace`, or
/// `None` (outside it, or not a plain path). A relative path is taken
/// against `cwd`. The file itself need not exist (a file about to be written).
pub fn relative(workspace: &Path, cwd: Option<&Path>, path: &str) -> Option<String> {
    if path.is_empty() || path.contains('\0') {
        return None;
    }
    let path = Path::new(path);
    let path = if path.is_absolute() {
        path.to_path_buf()
    } else {
        cwd?.join(path)
    };
    let mut clean = PathBuf::new();
    for component in path.components() {
        match component {
            Component::RootDir => clean.push("/"),
            Component::Normal(part) => clean.push(part),
            Component::CurDir => {}
            Component::ParentDir => {
                if !clean.pop() {
                    return None;
                }
            }
            Component::Prefix(_) => return None,
        }
    }
    let root = workspace.canonicalize().ok()?;
    // The deepest existing folder is resolved (macOS's /var and /tmp are links).
    let mut existing = clean.clone();
    let mut rest = Vec::new();
    let resolved = loop {
        if let Ok(found) = existing.canonicalize() {
            break found;
        }
        rest.push(existing.file_name()?.to_owned());
        if !existing.pop() {
            return None;
        }
    };
    let mut full = resolved;
    for part in rest.into_iter().rev() {
        full.push(part);
    }
    let inside = full.strip_prefix(&root).ok()?;
    let text = inside.to_str()?;
    (!text.is_empty()).then(|| text.to_owned())
}

/// The files a patch (Codex's `apply_patch` format) touches, from any string
/// of a tool's input: `*** Update File:`, `*** Add File:`, `*** Delete File:`
/// and `*** Move to:` lines, in order, each once.
pub fn patch_paths(tool_input: &Value) -> Vec<String> {
    const MARKS: [&str; 4] = [
        "*** Update File: ",
        "*** Add File: ",
        "*** Delete File: ",
        "*** Move to: ",
    ];
    fn strings<'a>(value: &'a Value, out: &mut Vec<&'a str>) {
        match value {
            Value::String(s) => out.push(s),
            Value::Array(items) => items.iter().for_each(|v| strings(v, out)),
            Value::Object(map) => map.values().for_each(|v| strings(v, out)),
            _ => {}
        }
    }
    let mut texts = Vec::new();
    strings(tool_input, &mut texts);
    let mut paths: Vec<String> = Vec::new();
    for text in texts.into_iter().filter(|t| t.contains("*** Begin Patch")) {
        for line in text.lines() {
            if let Some(path) = MARKS.iter().find_map(|m| line.strip_prefix(m)) {
                let path = path.trim().to_owned();
                if !path.is_empty() && !paths.contains(&path) {
                    paths.push(path);
                }
            }
        }
    }
    paths
}

/// Claude Code's moment for a hook payload, the paths made relative to the
/// task's `workspace`.
pub fn claude_moment(value: &Value, workspace: &Path) -> Option<Moment> {
    let cwd = value["cwd"].as_str().map(Path::new);
    let tool = value["tool_name"].as_str().unwrap_or("");
    let input = &value["tool_input"];
    let paths = |keys: &[&str]| -> Vec<String> {
        keys.iter()
            .filter_map(|k| input[*k].as_str())
            .filter_map(|p| relative(workspace, cwd, p))
            .collect()
    };
    match value["hook_event_name"].as_str()? {
        "SessionStart" => Some(Moment::Start),
        "UserPromptSubmit" => Some(Moment::Prompt),
        "PostToolUse" if matches!(tool, "Read" | "Grep" | "Glob") => {
            Some(Moment::Read(paths(&["file_path", "path"])))
        }
        "PreToolUse" if matches!(tool, "Edit" | "Write" | "MultiEdit") => {
            Some(Moment::Edit(paths(&["file_path"])))
        }
        "PreToolUse" if tool == "Bash" => shell_edit(input, workspace, cwd),
        _ => None,
    }
}

/// XP10: a moment with nothing of the task's own project is no moment.
pub fn own(moment: Option<Moment>) -> Option<Moment> {
    match moment {
        Some(Moment::Read(paths) | Moment::Edit(paths)) if paths.is_empty() => None,
        moment => moment,
    }
}

/// XP10: Claude Code's moment for files in one of the task's copies: a file
/// tool's read or search, or an edit about to happen (the first copy named),
/// a shell command's included.
pub fn claude_copy_moment(value: &Value, copies: &[crate::place::CopySpec]) -> Option<Moment> {
    let cwd = value["cwd"].as_str().map(Path::new);
    let tool = value["tool_name"].as_str().unwrap_or("");
    let keys: &[&str] = match (value["hook_event_name"].as_str()?, tool) {
        ("PostToolUse", "Read" | "Grep" | "Glob") => &["file_path", "path"],
        ("PreToolUse", "Edit" | "Write" | "MultiEdit") => &["file_path"],
        ("PreToolUse", "Bash") => return shell_copy_moment(&value["tool_input"], cwd, copies),
        _ => return None,
    };
    let paths: Vec<&str> = keys
        .iter()
        .filter_map(|k| value["tool_input"][*k].as_str())
        .collect();
    in_copies(copies, cwd, &paths)
}

/// A shell command about to write files (AF1's forms) in one of the task's
/// copies (XP11: Claude Code edited its copy with `sed -i`).
pub fn shell_copy_moment(
    input: &Value,
    cwd: Option<&Path>,
    copies: &[crate::place::CopySpec],
) -> Option<Moment> {
    let targets = crate::shell_writes::targets(input["command"].as_str()?, cwd);
    let paths: Vec<&str> = targets.iter().filter_map(|p| p.to_str()).collect();
    in_copies(copies, None, &paths)
}

/// The first copy any of `paths` is in, with those paths relative to it.
pub fn in_copies(
    copies: &[crate::place::CopySpec],
    cwd: Option<&Path>,
    paths: &[&str],
) -> Option<Moment> {
    copies.iter().find_map(|copy| {
        let found: Vec<String> = paths
            .iter()
            .filter_map(|p| relative(Path::new(&copy.workspace), cwd, p))
            .collect();
        (!found.is_empty()).then(|| Moment::InCopy {
            copy: copy.clone(),
            paths: found,
        })
    })
}

/// AF1: a shell command that writes files (`sed -i`, a redirection, a
/// here-document into a file) is an edit of those inside the workspace;
/// `None` for one that writes none Atlas can name (`shell_command`).
fn shell_edit(input: &Value, workspace: &Path, cwd: Option<&Path>) -> Option<Moment> {
    let command = input["command"].as_str()?;
    let paths: Vec<String> = crate::shell_writes::targets(command, cwd)
        .iter()
        .filter_map(|p| relative(workspace, None, p.to_str()?))
        .collect();
    let names = crate::agents::contested::names(command, cwd, workspace);
    (!paths.is_empty()).then_some(Moment::Command {
        writes: paths,
        names,
    })
}

/// MG6: a shell command about to run that writes nothing Noon can name, for the files
/// its text names; asked last, after a copy's and another project's files.
pub fn shell_command(value: &Value, workspace: &Path) -> Option<Moment> {
    if value["hook_event_name"] != "PreToolUse" || value["tool_name"] != "Bash" {
        return None;
    }
    let command = value["tool_input"]["command"].as_str()?;
    let cwd = value["cwd"].as_str().map(Path::new);
    let names = crate::agents::contested::names(command, cwd, workspace);
    (!names.is_empty()).then_some(Moment::Command {
        writes: Vec::new(),
        names,
    })
}

/// Codex's moment for a raw hook payload (read before its command's 16 KiB
/// rule): a patch, through its `apply_patch` tool or a shell command running
/// `apply_patch`, is an edit of the files it names, as is a shell command
/// that writes files (AF1).
pub fn codex_moment(value: &Value, workspace: &Path) -> Option<Moment> {
    let cwd = value["cwd"].as_str().map(Path::new);
    match value["hook_event_name"].as_str()? {
        "SessionStart" => Some(Moment::Start),
        "UserPromptSubmit" => Some(Moment::Prompt),
        "PreToolUse" => {
            let paths: Vec<String> = patch_paths(&value["tool_input"])
                .iter()
                .filter_map(|p| relative(workspace, cwd, p))
                .collect();
            if paths.is_empty() {
                shell_edit(&value["tool_input"], workspace, cwd)
            } else {
                Some(Moment::Edit(paths))
            }
        }
        _ => None,
    }
}

/// MG2: the moment of a tool call that named nothing Noon follows, once it
/// finished (Claude Code tells a failed one apart; Codex doesn't).
pub fn finished_tool(event: &str) -> Option<Moment> {
    matches!(event, "PostToolUse" | "PostToolUseFailure").then_some(Moment::Tool)
}
