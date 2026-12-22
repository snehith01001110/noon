//! PL13: freeing merged workspaces without a click. One proof: every workspace goes
//! through Workspace Cleanup's own preview and commit (`workspace_cleanup_journal`),
//! which prove everything again; "automatic" adds rules the user's own cleanup
//! doesn't need, checked on the commit's fresh admission before anything is removed:
//!
//! 1. the agent has ended, and the task was merged (or first seen merged) at least
//!    the setting's days ago (1, 3 or 7; 3 until the user chooses, from a day after the
//!    app told them so, MG12b; at the worktree limit a starting task doesn't wait for
//!    those three);
//!    Noon never stops an agent to free its workspace;
//! 2. merged by ancestry (the cleanup's own proof; its branch is deleted only then);
//! 3. the files Git ignores in it are only: what the project's setup brought along,
//!    unchanged since; folders Noon knows as dependencies or build output; `.DS_Store`
//!    and Claude's `.claude/settings.local.json`. Anything else keeps the workspace
//!    and is named ("has files only you can judge");
//! 4. no file of it is open and unsaved in Noon (the app says which), and it is
//!    within the cleanup's 2 GiB / 30 s checking budget.
//!
//! The scheduler (`server/auto_free.rs`) looks at one finished workspace a minute,
//! never in the runtime's first five minutes nor while anything starts, merges or
//! cleans; its looks also give the standing total ("12.4 GB in finished workspaces
//! · 3 can be freed"). An interrupted freeing is CL8's: it needs attention and is
//! never retried by itself.

use crate::database::Session;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{os::unix::fs::MetadataExt, path::Path};

/// How long a workspace's freed record is kept.
pub const FREED_DAYS: i64 = 30;
pub const DAY_MS: i64 = 24 * 60 * 60 * 1000;

/// Now, moved by `ATLAS_TEST_NOW_OFFSET_MS` in debug builds (the day-count tests).
pub fn now() -> i64 {
    #[cfg(debug_assertions)]
    if let Some(offset) = std::env::var("ATLAS_TEST_NOW_OFFSET_MS")
        .ok()
        .and_then(|v| v.parse::<i64>().ok())
    {
        return crate::protocol::now() + offset;
    }
    crate::protocol::now()
}

/// What the scheduler last saw of a finished workspace.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Seen {
    pub bytes: Option<u64>,
    /// It passed every rule but the days (and the user's setting).
    pub can_free: bool,
    /// Why it is kept, in a sentence.
    pub kept: Option<String>,
    /// When a look first found it merged at its current commit (Unix ms).
    pub merged_since: Option<i64>,
    /// That commit: new commits (a resumed task's) start the days again.
    pub head: Option<String>,
    /// This look found it merged (the cleanup's preview was eligible).
    pub eligible: bool,
    pub at: i64,
}

/// One freed workspace, for Cleanup's "Freed automatically" (30 days).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Freed {
    pub session_id: String,
    pub title: String,
    pub project_id: String,
    pub bytes: Option<u64>,
    pub at: i64,
    /// MG12b: the task it made room for, at the worktree limit.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub for_task: Option<String>,
}

/// Rule 3, on a cleanup preview of `workspace`: nil when every ignored entry is one
/// Noon recognises, else the sentence that keeps it.
pub fn judge_ignored(preview: &Value, workspace: &Path, brought: &[Value]) -> Option<String> {
    if preview["disposable_omitted"].as_u64().unwrap_or(0) > 0 {
        return Some(
            "it has more files Git ignores than Noon lists; it has files only you can judge".into(),
        );
    }
    let mut unknown = Vec::new();
    for entry in preview["disposable"].as_array().into_iter().flatten() {
        let path = entry["path"].as_str().unwrap_or_default();
        if entry["kind"] == "litter"
            || crate::project_setup::known_folder(workspace, path)
            || brought_unchanged(workspace, path, brought)
        {
            continue;
        }
        unknown.push(path.trim_end_matches('/').to_owned());
    }
    (!unknown.is_empty()).then(|| {
        let names = unknown
            .iter()
            .take(5)
            .cloned()
            .collect::<Vec<_>>()
            .join(", ");
        format!(
            "it has files only you can judge: {names}{}",
            if unknown.len() > 5 { ", …" } else { "" }
        )
    })
}

/// A path the project's setup brought along (PL3's record: `[path, kind, size, inode,
/// ctime_ns]`), still that file: same kind, size, inode and change time. A folder
/// counts only when everything under it was brought and is unchanged.
fn brought_unchanged(workspace: &Path, path: &str, brought: &[Value]) -> bool {
    let path = path.trim_end_matches('/');
    let mut matched = false;
    for row in brought {
        let Some(row) = row.as_array() else { continue };
        let Some(recorded) = row.first().and_then(Value::as_str) else {
            continue;
        };
        if recorded != path && !recorded.starts_with(&format!("{path}/")) {
            continue;
        }
        let Ok(meta) = std::fs::symlink_metadata(workspace.join(recorded)) else {
            return false;
        };
        // PL3 writes the change time as a string (nanoseconds overflow a JSON
        // number's exact range); an older record may hold a number.
        let ctime = row.get(4).and_then(|v| {
            v.as_i64()
                .or_else(|| v.as_str().and_then(|s| s.parse::<i64>().ok()))
        });
        let same = row.get(2).and_then(Value::as_u64) == Some(meta.size())
            && row.get(3).and_then(Value::as_u64) == Some(meta.ino())
            && ctime == Some(meta.ctime() * 1_000_000_000 + meta.ctime_nsec());
        if !same {
            return false;
        }
        matched = true;
    }
    if !matched {
        return false;
    }
    // A brought folder: nothing in it that wasn't brought.
    let full = workspace.join(path);
    if full.is_dir() {
        let recorded: std::collections::BTreeSet<&str> = brought
            .iter()
            .filter_map(|r| r.as_array()?.first()?.as_str())
            .collect();
        // A walk cut short or a folder it can't read: not judged, so kept.
        let Some(entries) = walkdir(&full) else {
            return false;
        };
        for entry in entries {
            let Ok(relative) = entry.strip_prefix(workspace) else {
                return false;
            };
            let relative = relative.to_string_lossy();
            if entry.is_file() && !recorded.contains(relative.as_ref()) {
                return false;
            }
        }
    }
    true
}

/// Every non-folder entry under `root`; None past 20,000 entries or on any folder or
/// entry it can't read, so nothing unseen passes.
fn walkdir(root: &Path) -> Option<Vec<std::path::PathBuf>> {
    let mut out = Vec::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for entry in std::fs::read_dir(&dir).ok()? {
            let entry = entry.ok()?;
            let path = entry.path();
            if entry.file_type().ok()?.is_dir() {
                stack.push(path);
            } else {
                out.push(path);
            }
            if out.len() + stack.len() > 20_000 {
                return None;
            }
        }
    }
    Some(out)
}

/// The record of what the project's setup brought into this task's workspace.
pub fn brought(data: &Path, session: &str) -> Vec<Value> {
    std::fs::read(data.join("task-setup").join(format!("{session}.json")))
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default()
}

/// Whether a finished task's workspace qualifies on its days: merged at least `days`
/// ago, counted from the latest of its last Noon merge, the look that first found it
/// merged since it last wasn't, and its agent's end; its agent ended.
pub fn old_enough(session: &Session, merged_since: Option<i64>, days: i64, now: i64) -> bool {
    matches!(
        session.state.as_str(),
        "stopped" | "exited" | "failed" | "interrupted"
    ) && merged_since
        .is_some_and(|since| now - since.max(session.ended_at.unwrap_or(i64::MIN)) >= days * DAY_MS)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_ignored_files_noon_recognises_let_a_workspace_go() {
        let root = tempfile::tempdir().unwrap();
        let w = root.path();
        std::fs::write(w.join("package.json"), "{}").unwrap();
        std::fs::create_dir_all(w.join("node_modules/x")).unwrap();
        std::fs::create_dir_all(w.join("dist")).unwrap();
        std::fs::write(w.join(".env"), "KEY=1").unwrap();
        let meta = std::fs::symlink_metadata(w.join(".env")).unwrap();
        // As PL3 writes it (`task_setup::save_record`): the change time as a string.
        let record = vec![json!([
            ".env",
            "file",
            meta.size(),
            meta.ino(),
            (meta.ctime() * 1_000_000_000 + meta.ctime_nsec()).to_string()
        ])];
        let preview = |entries: Value, omitted: u64| json!({"disposable": entries, "disposable_omitted": omitted});
        let known = json!([{"path":"node_modules/","kind":"ignored"},{"path":"dist/","kind":"ignored"},
                           {"path":".DS_Store","kind":"litter"},{"path":".env","kind":"ignored"}]);
        assert_eq!(judge_ignored(&preview(known.clone(), 0), w, &record), None);
        // An ignored file nobody brought keeps it, named.
        std::fs::write(w.join("dev.sqlite"), "data").unwrap();
        let unknown = json!([{"path":"dev.sqlite","kind":"ignored"},{"path":"node_modules/","kind":"ignored"}]);
        assert!(judge_ignored(&preview(unknown, 0), w, &record)
            .unwrap()
            .contains("dev.sqlite"));
        // A brought file changed since keeps it.
        std::fs::write(w.join(".env"), "KEY=2 changed").unwrap();
        assert!(judge_ignored(
            &preview(json!([{"path":".env","kind":"ignored"}]), 0),
            w,
            &record
        )
        .unwrap()
        .contains(".env"));
        // `dist` beside no manifest isn't build output; more entries than listed keep it.
        std::fs::remove_file(w.join("package.json")).unwrap();
        assert!(judge_ignored(
            &preview(json!([{"path":"dist/","kind":"ignored"}]), 0),
            w,
            &[]
        )
        .is_some());
        assert!(judge_ignored(&preview(json!([]), 3), w, &[]).is_some());
    }

    #[test]
    fn the_days_count_from_the_merge_and_only_for_an_ended_agent() {
        let mut session: Session = serde_json::from_value(json!({"id":"s","project_id":"p","title":"t","provider":"Shell",
            "program":"/bin/sh","args":[],"workspace":"/w","branch":"atlas/s","state":"exited","created_at":0,
            "exit_code":null,"error":null,"attention":false})).unwrap();
        assert!(old_enough(&session, Some(0), 3, 3 * DAY_MS));
        assert!(!old_enough(&session, Some(0), 3, 3 * DAY_MS - 1));
        assert!(!old_enough(&session, None, 1, 100 * DAY_MS), "never merged");
        // Counted from the agent's end when that came after the merge (a resume).
        session.ended_at = Some(2 * DAY_MS);
        assert!(!old_enough(&session, Some(0), 3, 3 * DAY_MS));
        assert!(old_enough(&session, Some(0), 3, 5 * DAY_MS));
        session.state = "running".into();
        assert!(
            !old_enough(&session, Some(0), 1, 100 * DAY_MS),
            "an agent is never stopped for it"
        );
    }
}
