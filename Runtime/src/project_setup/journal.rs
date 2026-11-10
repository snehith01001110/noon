//! FD2: the setup's journal. Before `project.setup` writes anything it
//! records, in the runtime database (`metadata`, key
//! `project_setup:<operation_id>`), the folder, what it will create and each
//! step, then the `.git` folder's inode and birth time once `git init` made
//! it. A Noon stopped midway is put right at its next start (`sweep`): a
//! journal whose first commit exists is registered; one whose commit never
//! finished has what Noon created removed (a `.git` only when the journal
//! proves it is Noon's and it holds no commit, a `.gitignore` only when it
//! still holds what Noon wrote) and a repository's own index put back. A
//! `.git` Noon didn't create is never removed.
use super::job::{Record, STEP_DEADLINE};
use anyhow::{Context, Result};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    time::{Duration, UNIX_EPOCH},
};

/// An `index.lock` older than this is a dead Git's (a step's deadline is 10
/// minutes); a younger one may be a Git still finishing for a killed runtime.
const STALE_LOCK: Duration = Duration::from_secs(900);
pub const JOURNAL: &str = "project_setup:";

/// When `git init` made the `.git` folder: what proves it is Noon's.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Birth {
    pub inode: u64,
    /// Seconds and nanoseconds since the epoch; None where the file system
    /// keeps no birth time.
    pub created: Option<(i64, u32)>,
}
impl Birth {
    pub(super) fn of(path: &Path) -> Option<Self> {
        let meta = std::fs::symlink_metadata(path).ok()?;
        meta.is_dir().then(|| Self {
            inode: meta.ino(),
            created: created(&meta),
        })
    }
}
pub(super) fn created(meta: &std::fs::Metadata) -> Option<(i64, u32)> {
    let since = meta.created().ok()?.duration_since(UNIX_EPOCH).ok()?;
    Some((since.as_secs() as i64, since.subsec_nanos()))
}

/// A repository's index as it was before `add -A` (a repository with no
/// commits): its path and the copy kept in Noon's data folder, if it existed.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Index {
    pub path: String,
    pub backup: Option<String>,
    /// The folder holding the index (the repository's Git directory) when
    /// the copy was taken: the index is put back only into that folder.
    #[serde(default)]
    pub git_dir: Option<Birth>,
}

/// The journal entry.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Journal {
    pub root: String,
    pub kind: String,
    pub step: String,
    /// Milliseconds since the epoch.
    pub started_at: i64,
    /// Noon runs `git init` (a plain folder).
    pub creates_git: bool,
    pub git: Option<Birth>,
    /// The `.gitignore` Noon writes, exactly.
    pub gitignore: Option<String>,
    pub index: Option<Index>,
}

/// Opens the worker's own connection (merge.rs's settings).
pub(super) fn connect(database: &Path) -> Result<Connection> {
    let mut conn = Connection::open(database)?;
    conn.busy_timeout(Duration::from_secs(10))?;
    conn.set_transaction_behavior(rusqlite::TransactionBehavior::Immediate);
    conn.pragma_update(None, "synchronous", "FULL")?;
    Ok(conn)
}
pub fn write_journal(conn: &Connection, operation_id: &str, journal: &Journal) -> Result<()> {
    conn.execute(
        "INSERT OR REPLACE INTO metadata(key,value) VALUES(?1,?2)",
        rusqlite::params![
            format!("{JOURNAL}{operation_id}"),
            serde_json::to_string(journal)?
        ],
    )
    .context("could not write the setup's journal")?;
    Ok(())
}
pub fn remove_journal(conn: &Connection, operation_id: &str, backups: &Path) {
    let _ = conn.execute(
        "DELETE FROM metadata WHERE key=?1",
        [format!("{JOURNAL}{operation_id}")],
    );
    let _ = std::fs::remove_file(backups.join(format!("{operation_id}.index")));
}

pub(super) fn has_commit(root: &Path) -> bool {
    crate::workspace::git(root, &["rev-parse", "--verify", "-q", "HEAD^{commit}"]).is_ok()
}

/// Whether the `.git` at `path` is the one the journal's `git init` made: the
/// recorded inode and birth time; or, when Noon stopped before recording them,
/// born after the journal and before its step deadline, with no ref at all.
fn ours(path: &Path, journal: &Journal) -> bool {
    let Ok(meta) = std::fs::symlink_metadata(path) else {
        return false;
    };
    if !meta.is_dir() {
        return false;
    }
    match &journal.git {
        Some(birth) => meta.ino() == birth.inode && created(&meta) == birth.created,
        None => {
            let Some((seconds, _)) = created(&meta) else {
                return false;
            };
            let born = seconds * 1000;
            let root = path.parent().unwrap_or(path);
            born + 2000 >= journal.started_at
                && born <= journal.started_at + STEP_DEADLINE.as_millis() as i64
                && crate::workspace::git(root, &["for-each-ref", "--count=1"])
                    .is_ok_and(|r| r.is_empty())
        }
    }
}

/// Whether a Git may still be working in the repository: an `index.lock`
/// younger than `STALE_LOCK`.
fn locked(root: &Path, journal: &Journal) -> bool {
    let lock = journal
        .index
        .as_ref()
        .map(|i| PathBuf::from(format!("{}.lock", i.path)))
        .unwrap_or_else(|| root.join(".git/index.lock"));
    std::fs::symlink_metadata(lock)
        .and_then(|m| m.modified())
        .is_ok_and(|at| at.elapsed().map_or(true, |age| age < STALE_LOCK))
}

/// Whether a repository's index is still the one the setup was working on,
/// so putting the copy back can't undo the user's later work: the Git
/// directory holding it is the one recorded (inode and birth time), and the
/// index was last written no later than the setup's `add` and `commit`
/// deadlines after the journal began (plus a minute). A missing index is
/// left alone when there is a copy (someone removed it), and is fine when
/// there was none.
fn index_untouched(index: &Index, journal: &Journal) -> bool {
    let path = Path::new(&index.path);
    let Some(recorded) = &index.git_dir else {
        return false;
    };
    if path.parent().and_then(Birth::of).as_ref() != Some(recorded) {
        return false;
    }
    match std::fs::symlink_metadata(path) {
        Ok(meta) => {
            let limit = journal.started_at + 2 * STEP_DEADLINE.as_millis() as i64 + 60_000;
            meta.is_file()
                && meta
                    .modified()
                    .ok()
                    .and_then(|at| at.duration_since(UNIX_EPOCH).ok())
                    .is_some_and(|at| (at.as_millis() as i64) <= limit)
        }
        Err(_) => index.backup.is_none(),
    }
}

/// Takes back what a setup whose commit never finished created: Noon's
/// `.gitignore` (only with Noon's content), Noon's `.git` (only with no
/// commit), a repository's index as it was. What was removed and what was
/// left (named relative to the folder).
pub fn undo(journal: &Journal) -> (Vec<String>, Vec<String>) {
    let root = PathBuf::from(&journal.root);
    let (mut removed, mut left) = (vec![], vec![]);
    if let Some(text) = &journal.gitignore {
        let path = root.join(".gitignore");
        match std::fs::read(&path) {
            Ok(found) if found == text.as_bytes() => match std::fs::remove_file(&path) {
                Ok(()) => removed.push(".gitignore".to_owned()),
                Err(_) => left.push(".gitignore".to_owned()),
            },
            // Noon's write never happened, or the file is someone else's.
            _ => {}
        }
    }
    let git = root.join(".git");
    // Before `initializing` Noon hasn't run `git init`: any `.git` is another's.
    let initialized = journal.step != "checking";
    if journal.creates_git && initialized && std::fs::symlink_metadata(&git).is_ok() {
        if ours(&git, journal) && !has_commit(&root) && std::fs::remove_dir_all(&git).is_ok() {
            removed.push(".git".to_owned());
        } else {
            left.push(".git".to_owned());
        }
    }
    if let Some(index) = &journal.index {
        let restored = if !index_untouched(index, journal) {
            diag!(
                "project setup: the index at {} changed since the setup; left as is",
                index.path
            );
            false
        } else {
            match &index.backup {
                Some(backup) => {
                    let staged = format!("{}.noon-setup", index.path);
                    std::fs::copy(backup, &staged)
                        .and_then(|_| std::fs::rename(&staged, &index.path))
                        .is_ok()
                }
                None => match std::fs::remove_file(&index.path) {
                    Ok(()) => true,
                    Err(error) => error.kind() == std::io::ErrorKind::NotFound,
                },
            }
        };
        if !restored {
            left.push("index".to_owned());
        }
    }
    (removed, left)
}

/// At `serve` start: each journal a previous runtime left. Its commit made:
/// `register` (the control loop's `project.add`) gives its project. Not made:
/// what Noon created is taken back (`undo`), unless a Git may still be
/// working there. The records `project.setup.operation` reports for them.
pub fn sweep(
    conn: &Connection,
    backups: &Path,
    mut register: impl FnMut(&Path) -> Result<Value>,
) -> Result<Vec<Record>> {
    let entries: Vec<(String, String)> = conn
        .prepare("SELECT key,value FROM metadata WHERE key LIKE 'project_setup:%'")?
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?;
    let mut records = vec![];
    for (key, value) in entries {
        let operation_id = key.trim_start_matches(JOURNAL).to_owned();
        let Ok(journal) = serde_json::from_str::<Journal>(&value) else {
            diag!("project setup {operation_id}: unreadable journal left as is");
            continue;
        };
        let root = PathBuf::from(&journal.root);
        let mut record = Record::new(operation_id.clone(), journal.root.clone());
        record.root = Some(root.clone());
        record.kind = Some(if journal.creates_git {
            "folder"
        } else {
            "unborn"
        });
        record.started_at = journal.started_at;
        let committed = root.is_dir() && has_commit(&root);
        if committed && matches!(journal.step.as_str(), "committing" | "committed") {
            match register(&root) {
                Ok(project) => {
                    record.project = Some(project);
                    record.end("done", None, None);
                }
                Err(error) => record.end(
                    "failed",
                    Some("register_failed"),
                    Some(format!("{error:#}")),
                ),
            }
            diag!("project setup {operation_id}: its first commit was made; registered");
        } else if committed {
            diag!(
                "project setup {operation_id}: a commit Noon didn't make is in {}; left as is",
                root.display()
            );
            record.end("failed", Some("interrupted"), Some("Noon stopped during the setup; the folder has a commit Noon didn't make, so nothing was removed".into()));
        } else if root.is_dir() && locked(&root, &journal) {
            diag!("project setup {operation_id}: Git may still be working in {}; kept for the next start", root.display());
            record.left = vec![".git".into()];
            record.end("failed", Some("interrupted"), Some("Noon stopped during the setup and Git may still be working there; it is checked again at Noon's next start".into()));
            records.push(record);
            continue;
        } else {
            let (removed, left) = undo(&journal);
            diag!("project setup {operation_id}: interrupted at {}; removed {removed:?}, left {left:?}", journal.step);
            record.removed = removed;
            record.left = left;
            record.end(
                "failed",
                Some("interrupted"),
                Some("Noon stopped during the setup; what it had created was removed".into()),
            );
        }
        let _ = conn.execute("DELETE FROM metadata WHERE key=?1", [&key]);
        let _ = std::fs::remove_file(backups.join(format!("{operation_id}.index")));
        records.push(record);
    }
    Ok(records)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    fn git(dir: &Path, args: &[&str]) {
        let ok = Command::new("git")
            .arg("-C")
            .arg(dir)
            .args(args)
            .output()
            .unwrap()
            .status
            .success();
        assert!(ok, "git {args:?}");
    }
    fn journal(root: &Path, creates_git: bool) -> Journal {
        Journal {
            root: root.to_string_lossy().into_owned(),
            kind: "folder".into(),
            step: "adding".into(),
            started_at: crate::protocol::now() - 1000,
            creates_git,
            git: None,
            gitignore: None,
            index: None,
        }
    }

    #[test]
    fn undo_removes_only_what_noon_made() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        std::fs::write(root.join("keep.txt"), b"mine").unwrap();
        let mut entry = journal(&root, true);
        git(&root, &["init", "-q"]);
        entry.git = Birth::of(&root.join(".git"));
        entry.gitignore = Some("/node_modules/\n".into());
        std::fs::write(root.join(".gitignore"), b"/node_modules/\n").unwrap();
        let (removed, left) = undo(&entry);
        assert_eq!(
            (removed, left),
            (vec![".gitignore".to_owned(), ".git".to_owned()], vec![])
        );
        assert_eq!(std::fs::read(root.join("keep.txt")).unwrap(), b"mine");

        // Another `.git` at the path (a user's, made again): left.
        git(&root, &["init", "-q"]);
        let (removed, left) = undo(&entry);
        assert!(removed.is_empty());
        assert_eq!(left, [".git"]);
        // A `.gitignore` that isn't Noon's content: left alone, not reported.
        std::fs::write(root.join(".gitignore"), b"user's\n").unwrap();
        let (_, left) = undo(&entry);
        assert_eq!(std::fs::read(root.join(".gitignore")).unwrap(), b"user's\n");
        assert_eq!(left, [".git"]);
    }

    #[test]
    fn without_a_recorded_birth_only_a_fresh_empty_git_is_noons() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        git(&root, &["init", "-q"]);
        let fresh = journal(&root, true);
        assert!(ours(&root.join(".git"), &fresh));
        // Born before the journal (the clock moved, or the user's): not Noon's.
        let mut later = journal(&root, true);
        later.started_at += 60_000;
        assert!(!ours(&root.join(".git"), &later));
        // A repository with a ref (a commit): not Noon's to remove.
        std::fs::write(root.join("a"), b"a").unwrap();
        git(&root, &["add", "-A"]);
        git(
            &root,
            &[
                "-c",
                "user.name=T",
                "-c",
                "user.email=t@e.invalid",
                "commit",
                "-qm",
                "c",
            ],
        );
        assert!(!ours(&root.join(".git"), &fresh));
        let (removed, left) = undo(&fresh);
        assert!(removed.is_empty());
        assert_eq!(left, [".git"]);
    }

    #[test]
    fn a_repositorys_index_is_put_back() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        git(&root, &["init", "-q"]);
        std::fs::write(root.join("staged"), b"s").unwrap();
        git(&root, &["add", "staged"]);
        let index = root.join(".git/index");
        let backup = root.join("backup");
        std::fs::copy(&index, &backup).unwrap();
        let before = std::fs::read(&index).unwrap();
        std::fs::write(root.join("other"), b"o").unwrap();
        git(&root, &["add", "-A"]);
        assert_ne!(std::fs::read(&index).unwrap(), before);
        let mut entry = journal(&root, false);
        entry.index = Some(Index {
            path: index.to_string_lossy().into_owned(),
            backup: Some(backup.to_string_lossy().into_owned()),
            git_dir: Birth::of(&root.join(".git")),
        });
        let (_, left) = undo(&entry);
        assert!(left.is_empty());
        assert_eq!(std::fs::read(&index).unwrap(), before);
        assert!(root.join(".git").is_dir());
    }

    #[test]
    fn an_index_changed_since_or_in_another_repository_is_left() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        git(&root, &["init", "-q"]);
        std::fs::write(root.join("a"), b"a").unwrap();
        git(&root, &["add", "a"]);
        let index = root.join(".git/index");
        let backup = root.join("backup");
        std::fs::copy(&index, &backup).unwrap();
        let entry = |started_at: i64, backup: Option<&Path>| {
            let mut entry = journal(&root, false);
            entry.started_at = started_at;
            entry.index = Some(Index {
                path: index.to_string_lossy().into_owned(),
                backup: backup.map(|b| b.to_string_lossy().into_owned()),
                git_dir: Birth::of(&root.join(".git")),
            });
            entry
        };
        // Written after the setup's window (the user staged since): kept.
        std::fs::write(root.join("b"), b"b").unwrap();
        git(&root, &["add", "b"]);
        let staged = std::fs::read(&index).unwrap();
        let long_ago = crate::protocol::now() - 3 * 3_600_000;
        for b in [Some(backup.as_path()), None] {
            let (_, left) = undo(&entry(long_ago, b));
            assert_eq!(left, ["index"]);
            assert_eq!(std::fs::read(&index).unwrap(), staged);
        }
        // Another repository at the path (made again): kept, though recent.
        let recorded = entry(crate::protocol::now() - 1000, Some(&backup));
        std::fs::remove_dir_all(root.join(".git")).unwrap();
        git(&root, &["init", "-q"]);
        git(&root, &["add", "a", "b"]);
        let theirs = std::fs::read(&index).unwrap();
        let (_, left) = undo(&recorded);
        assert_eq!(left, ["index"]);
        assert_eq!(std::fs::read(&index).unwrap(), theirs);
        // Without a recorded Git directory (an older journal): kept.
        let mut unrecorded = entry(crate::protocol::now() - 1000, Some(&backup));
        unrecorded.index.as_mut().unwrap().git_dir = None;
        assert_eq!(undo(&unrecorded).1, ["index"]);
    }
}
