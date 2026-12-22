//! MG7 (MANAGED_AGENTS_SPRINT.md): a project's branch that gained commits no task of
//! Noon's landed (the user's own, a pull, another branch's), kept for the tasks that
//! were running then and don't have them, as a merge's news is (`merge_news`): told
//! once, and dropped once the task's branch has them.
//!
//! A commit can arrive more than once: on a side branch and then on main, or again
//! after a reset was undone. So what a row holds is news to its own tasks only, a
//! task named by an earlier row is told just of the commits that row didn't hold, and
//! a row whose commits a reset took off its branch is set aside, not deleted: it comes
//! back with them under the same id, which `told.json` remembers.
//!
//! A table of its own, since a merge journal's row needs a task. Its columns are named
//! as the journal's, so what reads or updates one does the other. An older runtime
//! doesn't know the table and leaves it alone.

use crate::review::GitReader;
use anyhow::Result;
use base64::Engine;
use rusqlite::{params, Connection};
use std::collections::hash_map::Entry;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

/// The moves kept a project, the newest.
const KEPT: usize = 64;
/// Commits whose own files are listed one by one; past it, every file the move
/// changed counts as theirs, a landing's beside them included.
const LISTED: usize = 1_000;

/// At most this much of a list of files or commits is read; what follows is counted
/// as more (files) or not looked at (some 100,000 commits).
const LIST: usize = 4 * 1024 * 1024;

/// Commits that arrived in a branch by no task's landing.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Move {
    pub request: String,
    /// `refs/heads/main`.
    pub target_ref: String,
    pub before: String,
    pub after: String,
    /// How many commits, merges not counted.
    pub commits: usize,
    /// The files they changed that still differ (`merge_news`'s form).
    pub paths: Vec<(String, String)>,
    /// The running tasks they are news to.
    pub live: Vec<String>,
}

/// A row as the next look needs it.
#[derive(Clone, Debug)]
pub struct Told {
    request: String,
    target_ref: String,
    /// The branch's commit before and after the move.
    before: String,
    after: String,
    /// The tasks it was news to, those that took it since included.
    tasks: Vec<String>,
    dropped: bool,
}

impl Told {
    pub fn names_another(&self, reference: &str) -> bool {
        !self.dropped && self.target_ref != reference
    }
}

/// What a branch's move means for the rows.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Moves {
    pub gained: Vec<Move>,
    /// Rows whose commits a reset took off the branch, and those that name it from now
    /// on: back on it, or on it since the branch they came by is gone (`left`).
    pub dropped: Vec<String>,
    pub here: Vec<String>,
}

/// A look's facts about the move `before`..`after` of `reference`.
pub struct Moved<'a> {
    pub reference: &'a str,
    pub before: &'a str,
    pub after: &'a str,
    /// `after` holds `before`: not a reset or a rewrite.
    pub forward: bool,
    /// The tips Noon knows to have landed.
    pub known: BTreeSet<&'a str>,
    /// The running tasks without `after`, each with its branch's commit.
    pub behind: &'a [(String, String)],
    pub told: &'a [Told],
}

/// What the move brought and to whom it is news. After a reset or a rewrite nothing is
/// (what a copy lacks can't be said from one commit to the other).
pub fn since(git: &GitReader, moved: &Moved) -> Result<Moves> {
    let mut out = Moves::default();
    if !moved.forward {
        let gone = arrived(git, moved.after, moved.before)?;
        out.dropped = moved
            .told
            .iter()
            .filter(|r| !r.dropped && r.target_ref == moved.reference && gone.contains(&r.after))
            .map(|r| r.request.clone())
            .collect();
    }
    let here = arrived(git, moved.before, moved.after)?;
    let own = |r: &Told| r.target_ref == moved.reference;
    let rows = moved.told.iter().filter(|r| here.contains(&r.after));
    let rows: Vec<&Told> = rows.filter(|r| !r.dropped || own(r)).collect();
    let back = rows.iter().filter(|r| r.dropped);
    out.here = back.map(|r| r.request.clone()).collect();
    if !moved.forward {
        return Ok(out);
    }
    let commits = arriving(git, moved, None)?;
    // The tasks by the rows that told them of some of it already.
    let mut groups: BTreeMap<Vec<usize>, Vec<&(String, String)>> = BTreeMap::new();
    for task in moved.behind {
        let held = (0..rows.len()).filter(|n| rows[*n].tasks.contains(&task.0));
        groups.entry(held.collect()).or_default().push(task);
    }
    let mut told: HashMap<usize, HashSet<String>> = HashMap::new();
    for (held, tasks) in groups {
        let mut news = commits.clone();
        let mut request = format!("moved:{}:{}:{}", moved.reference, moved.before, moved.after);
        for n in held {
            let row = rows[n];
            // Its own commits, not all that led to them: those may never have been told.
            let told = match told.entry(n) {
                Entry::Occupied(told) => told.into_mut(),
                Entry::Vacant(new) => new.insert(arrived(git, &row.before, &row.after)?),
            };
            news.retain(|c| !told.contains(c));
            request.push_str(&format!("+{}", &row.after[..row.after.len().min(12)]));
        }
        let Some(mut news) = gained(git, moved, request, &news)? else {
            continue;
        };
        for (id, tip) in tasks {
            if lacks(git, moved, &news, tip)? {
                news.0.live.push(id.clone());
            }
        }
        if !news.0.live.is_empty() {
            out.gained.push(news.0);
        }
    }
    Ok(out)
}

/// The rows whose branch is gone (`branches`: every one there is) and whose commits
/// `after`, the checked-out branch's, holds: a side branch merged and deleted.
pub fn left(
    git: &GitReader,
    told: &[Told],
    branches: impl Fn() -> Result<BTreeMap<String, String>>,
    after: &str,
) -> Result<Vec<String>> {
    let branches = branches()?;
    let gone = |r: &&Told| !r.dropped && !branches.contains_key(&r.target_ref);
    let mut left = Vec::new();
    for row in told.iter().filter(gone) {
        if crate::outside_merge::contains(git, after, &row.after)? {
            left.push(row.request.clone());
        }
    }
    Ok(left)
}

/// The commits of `before..after`, the newest of very many.
fn arrived(git: &GitReader, before: &str, after: &str) -> Result<HashSet<String>> {
    let excluded = format!("^{before}");
    let (code, raw, _) = git.run_with(&["rev-list", after, &excluded], LIST, None, &[])?;
    anyhow::ensure!(code == 0, "git rev-list failed");
    Ok(String::from_utf8(raw)?.lines().map(str::to_owned).collect())
}

/// The move's commits, newest first, that no known tip (nor `tip`) holds; merges left out.
fn arriving(git: &GitReader, moved: &Moved, tip: Option<&str>) -> Result<Vec<String>> {
    let mut asked = format!("{}\n^{}\n", moved.after, moved.before);
    for tip in moved.known.iter().copied().chain(tip) {
        asked.push_str(&format!("^{tip}\n"));
    }
    // A task's commit that is gone since is no reason to fail.
    let args = ["rev-list", "--no-merges", "--ignore-missing", "--stdin"];
    let (code, raw, _) = git.run_with(&args, LIST, Some(asked.into_bytes()), &[])?;
    anyhow::ensure!(code == 0, "git rev-list failed");
    Ok(String::from_utf8(raw)?.lines().map(str::to_owned).collect())
}

/// Whether the move is news to a task whose branch is at `tip`: it lacks some of the
/// commits, and some of their files differ there (a squash of its own work doesn't).
fn lacks(
    git: &GitReader,
    moved: &Moved,
    (news, commits): &(Move, &[String]),
    tip: &str,
) -> Result<bool> {
    let missing: HashSet<String> = arriving(git, moved, Some(tip))?.into_iter().collect();
    if !commits.iter().any(|c| missing.contains(c)) {
        return Ok(false);
    }
    let args = [
        "diff-tree",
        "-r",
        "--no-renames",
        "--name-only",
        "-z",
        tip,
        moved.after,
    ];
    let (raw, cut) = files(git, &args, None)?;
    if cut {
        return Ok(true);
    }
    let differ: BTreeSet<&[u8]> = raw.split(|b| *b == 0).collect();
    Ok(news.paths.iter().any(|(status, path)| {
        status == "more"
            || base64::engine::general_purpose::STANDARD
                .decode(path)
                .is_ok_and(|path| differ.contains(path.as_slice()))
    }))
}

/// The files `commits` of the move changed, told to nobody yet; `None` when there are no
/// commits, or no file that still shows.
fn gained<'a>(
    git: &GitReader,
    moved: &Moved,
    request: String,
    commits: &'a [String],
) -> Result<Option<(Move, &'a [String])>> {
    let (before, after) = (moved.before, moved.after);
    if commits.is_empty() {
        return Ok(None);
    }
    let args = [
        "diff-tree",
        "-r",
        "--no-renames",
        "--name-status",
        "-z",
        before,
        after,
    ];
    let (mut raw, cut) = files(git, &args, None)?;
    // (A list that long is told as its first files "and more".)
    if !cut && commits.len() <= LISTED {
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
        let (out, cut) = files(git, &args, Some((commits.join("\n") + "\n").into_bytes()))?;
        if !cut {
            raw = only(&raw, &out);
        }
    }
    let paths = crate::merge_news::parse(&raw);
    let news = Move {
        request,
        target_ref: moved.reference.to_owned(),
        before: before.to_owned(),
        after: after.to_owned(),
        commits: commits.len(),
        paths,
        live: Vec::new(),
    };
    Ok((!news.paths.is_empty()).then_some((news, commits)))
}

/// `git diff-tree -z`'s list, and whether it was too long: cut after its last whole
/// field then.
pub fn files(git: &GitReader, args: &[&str], asked: Option<Vec<u8>>) -> Result<(Vec<u8>, bool)> {
    let (code, mut raw, cut) = git.run_with(args, LIST, asked, &[])?;
    anyhow::ensure!(code == 0, "git diff-tree failed");
    if cut {
        raw.truncate(raw.iter().rposition(|b| *b == 0).map_or(0, |at| at + 1));
    }
    Ok((raw, cut))
}

/// The entries of a `--name-status -z` list whose path is in the `-z` list `own`.
fn only(raw: &[u8], own: &[u8]) -> Vec<u8> {
    let own: BTreeSet<&[u8]> = own.split(|b| *b == 0).collect();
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
    kept
}

/// Keeps a move for the tasks it is news to. One kept already (the same commits back
/// after a reset, or the look made again) gains the tasks it doesn't name.
pub fn record(conn: &Connection, project: &str, moved: &Move, at: i64) -> Result<()> {
    if moved.live.is_empty() {
        return Ok(());
    }
    conn.execute(
        "INSERT INTO branch_moves(request_id, project_id, target_ref, expected_target,
             result_commit, updated_at, commits, changed_paths, live_sessions)
         VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
         ON CONFLICT(project_id, request_id) DO UPDATE SET
             updated_at=excluded.updated_at,
             live_sessions=(SELECT json_group_array(value) FROM (
                 SELECT value FROM json_each(coalesce(branch_moves.live_sessions, '[]'))
                 UNION SELECT value FROM json_each(excluded.live_sessions)
                 EXCEPT SELECT value FROM json_each(coalesce(branch_moves.took_sessions, '[]'))))",
        params![
            moved.request,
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

/// Sets the rows `moves` names aside, or makes them `reference`'s.
pub fn settle(conn: &Connection, project: &str, reference: &str, moves: &Moves) -> Result<()> {
    let dropped = "UPDATE branch_moves SET dropped=1 WHERE project_id=?1 AND request_id=?2";
    for request in &moves.dropped {
        conn.execute(dropped, params![project, request])?;
    }
    let here =
        "UPDATE branch_moves SET dropped=0, target_ref=?3 WHERE project_id=?1 AND request_id=?2";
    for request in &moves.here {
        conn.execute(here, params![project, request, reference])?;
    }
    Ok(())
}

/// The project's rows, for a look.
pub fn told(conn: &Connection, project: &str) -> Result<Vec<Told>> {
    let mut statement = conn.prepare_cached(
        "SELECT request_id, target_ref, expected_target, result_commit, live_sessions,
                took_sessions, dropped
         FROM branch_moves WHERE project_id=?1",
    )?;
    let tasks = |raw: Option<String>| -> Vec<String> {
        raw.and_then(|t| serde_json::from_str(&t).ok())
            .unwrap_or_default()
    };
    let rows = statement.query_map([project], |r| {
        let mut named = tasks(r.get(4)?);
        named.extend(tasks(r.get(5)?));
        Ok(Told {
            request: r.get(0)?,
            target_ref: r.get(1)?,
            before: r.get(2)?,
            after: r.get(3)?,
            tasks: named,
            dropped: r.get(6)?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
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
             dropped INTEGER NOT NULL DEFAULT 0,
             PRIMARY KEY(project_id, request_id)
         );",
    )?;
    Ok(())
}
