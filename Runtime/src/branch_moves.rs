//! MG7 (MANAGED_AGENTS_SPRINT.md): a project's branch that gained commits no task of
//! Noon's landed (the user's own, a pull, another branch's), kept for the tasks that
//! were running then and don't have them, as a merge's news is (`merge_news`): told
//! once, and dropped once the task's branch has them.
//!
//! A table of its own, since a merge journal's row needs a task. Its columns are named
//! as the journal's, so what reads or updates one does the other. An older runtime
//! doesn't know the table and leaves it alone.

use crate::review::GitReader;
use anyhow::Result;
use base64::Engine;
use rusqlite::{params, Connection};
use std::collections::BTreeSet;

/// The moves kept a project, the newest.
const KEPT: usize = 64;
/// Commits whose own files are listed one by one; past it, every file the move
/// changed counts as theirs, a landing's beside them included.
const LISTED: usize = 1_000;

/// Commits that arrived in a branch by no task's landing.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Move {
    /// `refs/heads/main`.
    pub target_ref: String,
    pub before: String,
    pub after: String,
    /// How many commits, merges not counted.
    pub commits: usize,
    /// The files they changed that still differ (`merge_news`'s form).
    pub paths: Vec<(String, String)>,
    /// The running tasks whose branch doesn't have `after`.
    pub live: Vec<String>,
}

/// How many commits of `before..after` `known` doesn't hold, merges left out.
fn count(git: &GitReader, before: &str, after: &str, known: &BTreeSet<&str>) -> Result<usize> {
    let raw = list(git, before, after, known, true)?;
    Ok(String::from_utf8(raw)?.trim().parse()?)
}

/// Those commits, or how many.
fn list(
    git: &GitReader,
    before: &str,
    after: &str,
    known: &BTreeSet<&str>,
    count: bool,
) -> Result<Vec<u8>> {
    let mut asked = format!("{after}\n^{before}\n");
    for tip in known {
        asked.push_str(&format!("^{tip}\n"));
    }
    // A task's commit that is gone since is no reason to fail.
    let mut args = vec!["rev-list", "--no-merges", "--ignore-missing", "--stdin"];
    args.extend(count.then_some("--count"));
    run(git, &args, asked.into_bytes())
}

/// Whether the move is news to a task whose branch is at `tip`: it lacks some of the
/// commits, and some of their files differ there (a squash of its own work doesn't).
pub fn lacks(git: &GitReader, moved: &Move, known: &BTreeSet<&str>, tip: &str) -> Result<bool> {
    let mut held = known.clone();
    held.insert(tip);
    if count(git, &moved.before, &moved.after, &held)? == 0 {
        return Ok(false);
    }
    let raw = git.bytes(&[
        "diff-tree",
        "-r",
        "--no-renames",
        "--name-only",
        "-z",
        tip,
        &moved.after,
    ])?;
    let differ: BTreeSet<&[u8]> = raw.split(|b| *b == 0).collect();
    Ok(moved.paths.iter().any(|(status, path)| {
        status == "more"
            || base64::engine::general_purpose::STANDARD
                .decode(path)
                .is_ok_and(|path| differ.contains(path.as_slice()))
    }))
}

/// The commits of `before..after` that `known` (tips landed or merged by Noon)
/// doesn't hold, and the files they changed, told to nobody yet; `None` when there
/// are none, or none that still shows.
pub fn gained(
    git: &GitReader,
    target_ref: &str,
    before: &str,
    after: &str,
    known: &BTreeSet<&str>,
) -> Result<Option<Move>> {
    let commits = count(git, before, after, known)?;
    if commits == 0 {
        return Ok(None);
    }
    let mut raw = git.bytes(&[
        "diff-tree",
        "-r",
        "--no-renames",
        "--name-status",
        "-z",
        before,
        after,
    ])?;
    if commits <= LISTED && commits < count(git, before, after, &BTreeSet::new())? {
        let args = [
            "diff-tree",
            "--stdin",
            "--root",
            "-r",
            "--no-renames",
            "--no-commit-id",
            "--name-only",
            "-z",
        ];
        let out = run(git, &args, list(git, before, after, known, false)?)?;
        let own: BTreeSet<&[u8]> = out.split(|b| *b == 0).collect();
        let mut kept = Vec::new();
        let mut fields = raw.split(|b| *b == 0);
        while let (Some(status), Some(path)) = (fields.next(), fields.next()) {
            if own.contains(path) {
                for field in [status, path] {
                    kept.extend_from_slice(field);
                    kept.push(0);
                }
            }
        }
        raw = kept;
    }
    let paths = crate::merge_news::parse(&raw);
    Ok((!paths.is_empty()).then(|| Move {
        target_ref: target_ref.to_owned(),
        before: before.to_owned(),
        after: after.to_owned(),
        commits,
        paths,
        live: Vec::new(),
    }))
}

/// Git's whole answer to `input`, which must succeed.
fn run(git: &GitReader, args: &[&str], input: Vec<u8>) -> Result<Vec<u8>> {
    let (code, out, cut) = git.run_with(args, 4 * 1024 * 1024, Some(input), &[])?;
    anyhow::ensure!(code == 0 && !cut, "git {} failed", args[0]);
    Ok(out)
}

/// Keeps a move for the tasks it is news to; one seen already isn't written again.
pub fn record(conn: &Connection, project: &str, moved: &Move, at: i64) -> Result<()> {
    if moved.live.is_empty() {
        return Ok(());
    }
    conn.execute(
        "INSERT OR IGNORE INTO branch_moves(request_id, project_id, target_ref, expected_target,
             result_commit, updated_at, commits, changed_paths, live_sessions)
         VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
        params![
            format!("moved:{}:{}", moved.before, moved.after),
            project,
            moved.target_ref,
            moved.before,
            moved.after,
            at,
            moved.commits as i64,
            serde_json::to_string(&moved.paths)?,
            serde_json::to_string(&moved.live)?,
        ],
    )?;
    conn.execute(
        "DELETE FROM branch_moves WHERE project_id=?1 AND rowid NOT IN
             (SELECT rowid FROM branch_moves WHERE project_id=?1 ORDER BY updated_at DESC, rowid DESC LIMIT ?2)",
        params![project, KEPT as i64],
    )?;
    Ok(())
}

/// Forgets the moves whose commit a reset or a rewrite took off the branch (`gone`).
pub fn forget(
    conn: &Connection,
    project: &str,
    reference: &str,
    gone: &BTreeSet<String>,
) -> Result<()> {
    let mut statement = conn.prepare_cached(
        "SELECT request_id, result_commit FROM branch_moves WHERE project_id=?1 AND target_ref=?2",
    )?;
    let rows: Vec<(String, String)> = statement
        .query_map([project, reference], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?;
    for (request, commit) in rows {
        if gone.contains(&commit) {
            conn.execute(
                "DELETE FROM branch_moves WHERE project_id=?1 AND request_id=?2",
                [project, &request],
            )?;
        }
    }
    Ok(())
}

pub fn migrate(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS branch_moves(
             request_id TEXT NOT NULL,
             project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
             target_ref TEXT NOT NULL,
             expected_target TEXT NOT NULL,
             result_commit TEXT NOT NULL,
             updated_at INTEGER NOT NULL,
             commits INTEGER NOT NULL,
             live_sessions TEXT,
             took_sessions TEXT,
             changed_paths TEXT,
             PRIMARY KEY(project_id, request_id)
         );",
    )?;
    Ok(())
}
