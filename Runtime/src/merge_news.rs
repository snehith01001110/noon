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
                .filter(|s| {
                    s.project_id == job.session.project_id
                        && s.id != job.session.id
                        && crate::agents::facts::is_live(s)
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
fn parse(raw: &[u8]) -> Vec<(String, String)> {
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

/// The merge journal's two columns, added as `merge::migrate` adds its own.
pub fn migrate(conn: &Connection) -> Result<()> {
    for column in ["changed_paths", "live_sessions"] {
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
