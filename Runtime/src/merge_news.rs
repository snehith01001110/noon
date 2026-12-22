//! PA1 (PARALLEL_SPRINT.md): what a merge changed, kept for the tasks that
//! were running when it was made. Their copies predate it, so the agents'
//! hooks tell them, once, which of their files the merge touched and how to
//! see it (`agents::facts::merges`). The hooks start no Git: the runtime
//! records the merge's files here, on the merge's own thread once it ends.
//!
//! Two columns of the merge journal (`integrations`), added like its other
//! later columns (`merge::migrate`), so an older runtime reads the table as
//! before: `changed_paths`, a JSON list of `[status, base64 path]` (the merge
//! commit's first-parent diff, names and statuses only, renames as a deletion
//! and an addition), and `live_sessions`, a JSON list of the project's other
//! tasks running when the merge began.

use anyhow::{Context, Result};
use base64::Engine;
use rusqlite::{params, Connection, OptionalExtension};
use std::path::PathBuf;
use std::time::{Duration, Instant};

/// At most this many files are kept for one merge (a larger one is said as
/// "and N more files" by the hooks).
pub const MAX_PATHS: usize = 2_000;

/// The `metadata` key of the commit a task's branch was at when its news was last
/// brought up to date (`updated`).
pub fn branch_read(session: &str) -> String {
    format!("branch_read:{session}")
}

/// What the merge's thread records once `merge::run` returns.
pub struct Pending {
    database: PathBuf,
    request_id: String,
    root: PathBuf,
    live: Vec<String>,
}

impl Pending {
    /// Captured on the merge's thread before it starts: the project's folder
    /// and its other running tasks (one started during the merge may already
    /// have the merged files; it is left out). `None`, logged, when the
    /// database can't be read: the merge goes ahead, untold.
    pub fn of(job: &crate::merge::Job) -> Option<Self> {
        let read = || -> Result<Self> {
            let db = crate::database::Database::open_read_only(&job.database)?;
            let root: String =
                db.0.query_row(
                    "SELECT path FROM projects WHERE id=?1",
                    [&job.session.project_id],
                    |r| r.get(0),
                )
                .context("the merged task's project")?;
            let live = db
                .sessions()?
                .iter()
                // A task still preparing may get its workspace after the
                // merge, with the merged files: left out.
                .filter(|s| {
                    s.project_id == job.session.project_id
                        && s.id != job.session.id
                        && crate::agents::facts::is_live(s)
                        && s.state != "preparing"
                        && s.base_commit.is_some()
                })
                .map(|s| s.id.clone())
                .collect();
            Ok(Self {
                database: job.database.clone(),
                request_id: job.request.request_id.clone(),
                root: PathBuf::from(root),
                live,
            })
        };
        read()
            .map_err(|error| diag!("merge news for {}: {error:#}", job.request.request_id))
            .ok()
    }

    /// Records what a completed merge changed; a failure is logged and the
    /// running tasks are told only that the task was merged.
    pub fn record(self) {
        if let Err(error) = self.try_record() {
            diag!("merge news for {}: {error:#}", self.request_id);
        }
    }

    fn try_record(&self) -> Result<()> {
        let conn = Connection::open(&self.database)?;
        conn.busy_timeout(Duration::from_secs(5))?;
        let row: Option<(String, String, Option<String>)> = conn
            .query_row(
                "SELECT state, expected_target, result_commit FROM integrations WHERE request_id=?1",
                [&self.request_id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?;
        let Some((state, before, Some(after))) = row else {
            return Ok(());
        };
        if state != "completed" || self.live.is_empty() {
            return Ok(());
        }
        let reader =
            crate::review::GitReader::until(&self.root, Instant::now() + Duration::from_secs(20))?;
        // Plumbing, names only: no diff driver or text conversion runs.
        let raw = reader.bytes(&[
            "diff-tree",
            "-r",
            "--no-renames",
            "--name-status",
            "-z",
            &before,
            &after,
        ])?;
        let paths = parse(&raw);
        conn.execute(
            "UPDATE integrations SET changed_paths=?2, live_sessions=?3 WHERE request_id=?1",
            params![
                self.request_id,
                serde_json::to_string(&paths)?,
                serde_json::to_string(&self.live)?
            ],
        )?;
        Ok(())
    }
}

/// `diff-tree --name-status -z`: status, NUL, path, NUL, …; at most
/// `MAX_PATHS`, then `["…", count of the rest]` in base64-free form.
pub(crate) fn parse(raw: &[u8]) -> Vec<(String, String)> {
    let mut fields = raw.split(|b| *b == 0).filter(|f| !f.is_empty());
    let mut paths = Vec::new();
    let mut rest = 0usize;
    while let (Some(status), Some(path)) = (fields.next(), fields.next()) {
        let status = match status.first() {
            Some(b'A') => "added",
            Some(b'D') => "deleted",
            _ => "modified",
        };
        if paths.len() < MAX_PATHS {
            paths.push((
                status.to_owned(),
                base64::engine::general_purpose::STANDARD.encode(path),
            ));
        } else {
            rest += 1;
        }
    }
    if rest > 0 {
        paths.push(("more".into(), rest.to_string()));
    }
    paths
}

/// After the merge: records what it changed when `Pending::of` could read
/// the tasks (`record`).
pub fn record(news: Option<Pending>) {
    if let Some(news) = news {
        news.record();
    }
}

/// After "Update from …" (PL11) succeeded in `session`'s workspace, or (OG2) its own
/// Git that may have taken the project's branch finished: a merge whose commit the
/// task's branch now contains is no longer told to it (moved from the row's
/// `live_sessions` to its `took_sessions`), and one it took and no longer contains
/// (the merge undone, a reset) is told again (moved back). The task's own branch is
/// what counts, not whatever its workspace has checked out. Each row changes in one
/// statement, so two tasks updated at once both land. A failure is logged; the task
/// may then be told about a merge it has.
pub fn updated(
    database: &std::path::Path,
    session: &crate::database::Session,
    reader: &crate::review::GitReader,
) {
    let run = || -> Result<()> {
        let conn = Connection::open(database)?;
        conn.busy_timeout(Duration::from_secs(5))?;
        let quoted = format!("\"{}\"", session.id);
        // MG7: a move of the branch is news as a merge is.
        let mut rows: Vec<(&str, String, String, bool)> = Vec::new();
        for (table, only) in [
            ("integrations", "state='completed' AND"),
            ("branch_moves", ""),
        ] {
            let mut statement = conn.prepare(&format!(
                "SELECT request_id, result_commit, instr(coalesce(live_sessions, ''), ?2) > 0
                 FROM {table}
                 WHERE project_id=?1 AND {only} result_commit IS NOT NULL
                   AND (instr(coalesce(live_sessions, ''), ?2) > 0
                        OR instr(coalesce(took_sessions, ''), ?2) > 0)"
            ))?;
            for row in statement.query_map(params![session.project_id, quoted], |r| {
                Ok((table, r.get(0)?, r.get(1)?, r.get(2)?))
            })? {
                rows.push(row?);
            }
        }
        // One commit for every row, and the one said to be read below.
        let branch = reader.text(&[
            "rev-parse",
            "--verify",
            &format!("refs/heads/{}^{{commit}}", session.branch),
        ])?;
        let branch = branch.trim();
        for (table, request, commit, live) in rows {
            // `merge-base --is-ancestor`: 0 contained, 1 not; anything else (a
            // deadline, an unknown commit) leaves the row as it is (OG2 review).
            let contained = match reader.run_with(
                &["merge-base", "--is-ancestor", &commit, branch],
                4096,
                None,
                &[],
            ) {
                Ok((0, _, _)) => true,
                Ok((1, _, _)) => false,
                _ => continue,
            };
            let (from, to) = match (live, contained) {
                (true, true) => ("live_sessions", "took_sessions"),
                (false, false) => ("took_sessions", "live_sessions"),
                _ => continue,
            };
            conn.execute(
                &format!(
                    "UPDATE {table} SET
                       {from}=(SELECT json_group_array(value)
                               FROM json_each(coalesce({table}.{from}, '[]')) WHERE value<>?2),
                       {to}=(SELECT json_group_array(value) FROM (
                               SELECT value FROM json_each(coalesce({table}.{to}, '[]')) WHERE value<>?2
                               UNION ALL SELECT ?2))
                     WHERE request_id=?1 AND project_id=?3"
                ),
                params![request, session.id, session.project_id],
            )?;
        }
        // MG2 review: until this says so, the hooks hold the news of a branch that has
        // just moved (`agents::facts::merges`).
        conn.execute(
            "INSERT INTO metadata(key, value) VALUES(?1, ?2)
             ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE value<>excluded.value",
            params![branch_read(&session.id), branch],
        )?;
        Ok(())
    };
    if let Err(error) = run() {
        diag!("merge news after an update of {}: {error:#}", session.id);
    }
}

/// PA7: updates this close together are told as one (an idle stretch in
/// which the project's branch moved twice).
const CHAIN_MS: i64 = 30 * 60 * 1000;

/// PA7: after "Update from …" succeeded, which files arrived in the task's
/// branch (its old head against the new merge commit), kept in `metadata` as
/// `update_news:<session>` (`{id, at, branch, paths}`, the newest update
/// only) for the task's hook to tell once. A failure is logged.
pub fn arrived(
    database: &std::path::Path,
    session: &crate::database::Session,
    reader: &crate::review::GitReader,
    old_head: &str,
    new_head: &str,
    target_ref: &str,
) {
    let run = || -> Result<()> {
        let conn = Connection::open(database)?;
        conn.busy_timeout(Duration::from_secs(5))?;
        let key = format!("update_news:{}", session.id);
        // Updates in a row (this one starts where the last ended): one news
        // from the first one's start, so no update's files are lost. The
        // agent may then hear the earlier files again, never miss them.
        let earlier: Option<String> = conn
            .query_row("SELECT value FROM metadata WHERE key=?1", [&key], |r| {
                r.get(0)
            })
            .optional()?;
        let earlier: serde_json::Value = earlier
            .and_then(|v| serde_json::from_str(&v).ok())
            .unwrap_or_default();
        let recent = earlier["at"]
            .as_i64()
            .is_some_and(|at| crate::protocol::now() - at < CHAIN_MS);
        let from = match (earlier["id"].as_str(), earlier["from"].as_str()) {
            (Some(id), Some(from)) if id == old_head && recent => from.to_owned(),
            _ => old_head.to_owned(),
        };
        let raw = reader.bytes(&[
            "diff-tree",
            "-r",
            "--no-renames",
            "--name-status",
            "-z",
            &from,
            new_head,
        ])?;
        let news = serde_json::json!({
            "id": new_head,
            "from": from,
            "at": crate::protocol::now(),
            "branch": target_ref.strip_prefix("refs/heads/").unwrap_or(target_ref),
            "paths": parse(&raw),
        });
        conn.execute(
            "INSERT INTO metadata(key,value) VALUES(?1,?2)
             ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            params![key, news.to_string()],
        )?;
        Ok(())
    };
    if let Err(error) = run() {
        diag!("update news for {}: {error:#}", session.id);
    }
}

/// The merge journal's two columns, added as `merge::migrate` adds its own.
pub fn migrate(conn: &Connection) -> Result<()> {
    // OG2: `took_sessions`, the tasks a merge isn't told to because they took it.
    for column in ["changed_paths", "live_sessions", "took_sessions"] {
        let present: i64 = conn.query_row(
            "SELECT COUNT(*) FROM pragma_table_info('integrations') WHERE name=?1",
            [column],
            |r| r.get(0),
        )?;
        if present == 0 {
            conn.execute_batch(&format!(
                "ALTER TABLE integrations ADD COLUMN {column} TEXT"
            ))?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_and_statuses_are_parsed_and_bounded() {
        let raw = b"M\0shop/text.py\0A\0tests/test_a.py\0D\0old\npath.py\0";
        let paths = parse(raw);
        let b64 = |p: &[u8]| base64::engine::general_purpose::STANDARD.encode(p);
        assert_eq!(
            paths,
            vec![
                ("modified".into(), b64(b"shop/text.py")),
                ("added".into(), b64(b"tests/test_a.py")),
                ("deleted".into(), b64(b"old\npath.py")),
            ]
        );
        let many: Vec<u8> = (0..MAX_PATHS + 3)
            .flat_map(|i| format!("M\0f{i}.py\0").into_bytes())
            .collect();
        let bounded = parse(&many);
        assert_eq!(bounded.len(), MAX_PATHS + 1);
        assert_eq!(bounded.last().unwrap(), &("more".into(), "3".into()));
    }
}
