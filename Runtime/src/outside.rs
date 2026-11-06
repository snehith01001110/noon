//! N10: work an agent does outside its task's workspace, in another checkout
//! of the same repository (AC0's executor moved its work to another worktree:
//! its hooks kept reporting, every path was dropped as outside the workspace,
//! and the map read as a quiet agent for an hour).
//!
//! A hook's read, search or edit of an existing path in another checkout of
//! the task's repository is journaled as `outside` (value `read`, `search`
//! or `edit`, no file). Like `presence`, each task's count and newest time
//! are kept beside the journal, in the same transaction (`outside:<session>`
//! in `metadata`), and the snapshot sends them (`outside`). No path is kept.
use crate::activity::Observation;
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};

const PREFIX: &str = "outside:";
const PREFIX_END: &str = "outside;";
pub const KIND: &str = "outside";

/// A task's work outside its workspace, as the snapshot sends it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Outside {
    #[serde(default)]
    pub reads: u64,
    #[serde(default)]
    pub searches: u64,
    #[serde(default)]
    pub edits: u64,
    /// The newest (Unix ms).
    #[serde(default)]
    pub at: i64,
}

fn key(session: &str) -> String {
    format!("{PREFIX}{session}")
}

/// Whether `value` is an `outside` record's value.
pub fn valid(value: &str) -> bool {
    matches!(value, "read" | "search" | "edit")
}

/// Counts an `outside` record; anything else changes nothing.
pub fn observe(conn: &Connection, event: &Observation) -> Result<()> {
    if event.kind != KIND {
        return Ok(());
    }
    let stored: Option<String> = conn
        .query_row(
            "SELECT value FROM metadata WHERE key=?1",
            [key(&event.session_id)],
            |r| r.get(0),
        )
        .optional()?;
    // Derived data: an unreadable value starts again.
    let mut outside: Outside = stored
        .and_then(|v| serde_json::from_str(&v).ok())
        .unwrap_or_default();
    match event.value.as_str() {
        "read" => outside.reads += 1,
        "search" => outside.searches += 1,
        _ => outside.edits += 1,
    }
    outside.at = outside.at.max(event.at);
    conn.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        params![key(&event.session_id), serde_json::to_string(&outside)?],
    )?;
    Ok(())
}

/// Every task's count, by session.
pub fn all(conn: &Connection) -> Result<HashMap<String, Outside>> {
    let mut stmt = conn.prepare("SELECT key,value FROM metadata WHERE key>=?1 AND key<?2")?;
    let rows = stmt.query_map(params![PREFIX, PREFIX_END], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
    })?;
    let mut found = HashMap::new();
    for row in rows {
        let (key, value) = row?;
        if let (Some(session), Ok(outside)) = (
            key.strip_prefix(PREFIX),
            serde_json::from_str::<Outside>(&value),
        ) {
            found.insert(session.to_owned(), outside);
        }
    }
    Ok(found)
}

pub fn forget(conn: &Connection, session: &str) -> Result<()> {
    conn.execute("DELETE FROM metadata WHERE key=?1", [key(session)])?;
    Ok(())
}

/// The repository's common Git folder for the checkout holding `path`: the
/// nearest `.git` above it, a folder or a worktree's `gitdir:` file (its
/// `commondir`). `None` outside any checkout.
fn common_dir(path: &Path) -> Option<PathBuf> {
    let mut folder = Some(path);
    while let Some(here) = folder {
        let git = here.join(".git");
        if let Ok(metadata) = std::fs::symlink_metadata(&git) {
            if metadata.is_dir() {
                return git.canonicalize().ok();
            }
            if metadata.is_file() && metadata.len() < 4096 {
                let text = std::fs::read_to_string(&git).ok()?;
                let gitdir = here.join(text.strip_prefix("gitdir:")?.trim());
                let common = match std::fs::read_to_string(gitdir.join("commondir")) {
                    Ok(relative) => gitdir.join(relative.trim()),
                    Err(_) => gitdir,
                };
                return common.canonicalize().ok();
            }
            return None;
        }
        folder = here.parent();
    }
    None
}

/// N10: whether a hook's `path` (relative ones against `cwd`) is an existing
/// file or folder in another checkout of the repository `workspace` belongs
/// to. The agent's own files elsewhere (its settings, a scratch folder) don't
/// count.
pub fn elsewhere_in_repository(workspace: &Path, cwd: Option<&Path>, path: &str) -> bool {
    if path.is_empty() || path.contains('\0') || path.len() > 4096 {
        return false;
    }
    let path = Path::new(path);
    let path = if path.is_absolute() {
        path.to_path_buf()
    } else {
        match cwd {
            Some(cwd) => cwd.join(path),
            None => return false,
        }
    };
    let (Ok(found), Ok(root)) = (path.canonicalize(), workspace.canonicalize()) else {
        return false;
    };
    if found.starts_with(&root) {
        return false;
    }
    let start = if found.is_dir() {
        found.as_path()
    } else {
        match found.parent() {
            Some(parent) => parent,
            None => return false,
        }
    };
    match (common_dir(start), common_dir(&root)) {
        (Some(theirs), Some(ours)) => theirs == ours,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    fn git(dir: &Path, args: &[&str]) {
        let status = Command::new("git")
            .args(args)
            .current_dir(dir)
            .env_remove("GIT_TRACE2")
            .env_remove("GIT_TRACE2_EVENT")
            .env_remove("GIT_TRACE2_PERF")
            .output()
            .unwrap();
        assert!(status.status.success(), "{:?}", status);
    }

    #[test]
    fn another_checkout_of_the_repository_is_elsewhere_and_nothing_else_is() {
        let dir = tempfile::tempdir().unwrap();
        let main = dir.path().join("main");
        std::fs::create_dir(&main).unwrap();
        git(&main, &["init", "-q"]);
        std::fs::write(main.join("a.txt"), "a").unwrap();
        git(&main, &["add", "a.txt"]);
        git(
            &main,
            &[
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@t",
                "commit",
                "-qm",
                "a",
            ],
        );
        let task = dir.path().join("task");
        let other = dir.path().join("other");
        git(&main, &["worktree", "add", "-q", task.to_str().unwrap()]);
        git(
            &main,
            &["worktree", "add", "-q", other.to_str().unwrap(), "-b", "o"],
        );
        let unrelated = dir.path().join("unrelated");
        std::fs::create_dir(&unrelated).unwrap();
        git(&unrelated, &["init", "-q"]);
        std::fs::write(unrelated.join("u.txt"), "u").unwrap();
        let scratch = dir.path().join("scratch.txt");
        std::fs::write(&scratch, "s").unwrap();

        let at = |p: &Path| elsewhere_in_repository(&task, None, p.to_str().unwrap());
        assert!(at(&other.join("a.txt")));
        assert!(at(&main.join("a.txt")));
        assert!(at(&other));
        assert!(elsewhere_in_repository(&task, Some(&other), "a.txt"));
        assert!(!at(&task.join("a.txt")));
        assert!(!at(&unrelated.join("u.txt")));
        assert!(!at(&scratch));
        assert!(!at(&other.join("missing.txt")));
        assert!(!elsewhere_in_repository(&task, None, "a.txt"));
    }

    #[test]
    fn records_are_counted_per_task_and_forgotten() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch("CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
            .unwrap();
        let record = |session: &str, kind: &str, value: &str, at: i64| Observation {
            session_id: session.into(),
            project_id: "p".into(),
            at,
            source: "claude_hooks".into(),
            kind: kind.into(),
            value: value.into(),
            file_id: None,
            actor_id: None,
            call_id: None,
            text: None,
        };
        for event in [
            record("s", KIND, "edit", 30),
            record("s", KIND, "read", 10),
            record("s", KIND, "edit", 20),
            record("s", "read", "Read", 40),
            record("t", KIND, "search", 5),
        ] {
            observe(&conn, &event).unwrap();
        }
        let found = all(&conn).unwrap();
        assert_eq!(
            found["s"],
            Outside {
                reads: 1,
                searches: 0,
                edits: 2,
                at: 30
            }
        );
        assert_eq!(found["t"].searches, 1);
        forget(&conn, "s").unwrap();
        assert!(!all(&conn).unwrap().contains_key("s"));
    }
}
