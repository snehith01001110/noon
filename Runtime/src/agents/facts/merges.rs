//! PA1: the merges this task's copy predates (it was running when each was
//! made), and what each touched of its work. Read from the merge journal's
//! `changed_paths` and `live_sessions` (`merge_news`) and the code graph; no
//! Git runs here.

use super::{Facts, TaskRef};
use anyhow::Result;
use base64::Engine;
use serde::Serialize;
use std::collections::BTreeSet;

/// At most this many merges are told about at once (the newest).
pub const MAX_MERGES: usize = 4;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Merged {
    /// The merge's request id: what `told.json` remembers.
    pub request: String,
    /// The task that was merged.
    pub task: TaskRef,
    /// The branch it was merged into (`main`).
    pub branch: String,
    pub at: i64,
    /// How many files the merge changed.
    pub files: usize,
    /// Files this task changed that the merge changed too.
    pub changed: Vec<String>,
    /// Merged files that this task's changes import.
    pub imports: Vec<String>,
    /// Merged files that import this task's changes.
    pub imported_by: Vec<String>,
    /// Every file the merge changed (for a note on a read or an edit).
    #[serde(skip)]
    pub all: BTreeSet<String>,
}

impl Merged {
    /// Whether the merge touched any of this task's work.
    pub fn touches(&self) -> bool {
        !(self.changed.is_empty() && self.imports.is_empty() && self.imported_by.is_empty())
    }
}

impl Facts {
    /// The merges this task's copy predates, oldest first, at most
    /// `MAX_MERGES`, with what each touched of this task's work. A journal
    /// without PA1's columns (an older runtime's data) has none.
    pub fn merges(&self) -> Result<Vec<Merged>> {
        self.merges_with(true)
    }

    /// The same without what each touched (`changed`, `imports`,
    /// `imported_by` empty): a read's or an edit's note needs only the
    /// merged files, and skips the code graph's queries.
    pub fn merged_files(&self) -> Result<Vec<Merged>> {
        self.merges_with(false)
    }

    fn merges_with(&self, touched: bool) -> Result<Vec<Merged>> {
        let rows = match self.merge_rows() {
            Ok(rows) => rows,
            Err(error) if error.to_string().contains("no such column") => return Ok(Vec::new()),
            Err(error) => return Err(error),
        };
        let store = if touched { self.store() } else { None };
        let mut out = Vec::new();
        for (request, session, target, at, paths, live) in rows {
            let live: Vec<String> = serde_json::from_str(&live).unwrap_or_default();
            if !live.contains(&self.session) || session == self.session {
                continue;
            }
            let pairs: Vec<(String, String)> = serde_json::from_str(&paths).unwrap_or_default();
            let mut raw = BTreeSet::new();
            let mut files = 0;
            for (status, path) in &pairs {
                if status == "more" {
                    files += path.parse::<usize>().unwrap_or(0);
                    continue;
                }
                files += 1;
                if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(path) {
                    raw.insert(bytes);
                }
            }
            let touched = match &store {
                Some(store) => crate::codegraph::merge_touch::touched(store, &self.session, &raw)?,
                None => Default::default(),
            };
            let lossy = |paths: Vec<Vec<u8>>| -> Vec<String> {
                paths
                    .iter()
                    .map(|p| String::from_utf8_lossy(p).into_owned())
                    .collect()
            };
            out.push(Merged {
                request,
                task: self.task_ref_of(&session),
                branch: target
                    .strip_prefix("refs/heads/")
                    .unwrap_or(&target)
                    .to_owned(),
                at,
                files,
                changed: lossy(touched.changed),
                imports: lossy(touched.imports),
                imported_by: lossy(touched.imported_by),
                all: raw
                    .iter()
                    .map(|p| String::from_utf8_lossy(p).into_owned())
                    .collect(),
            });
        }
        let skip = out.len().saturating_sub(MAX_MERGES);
        Ok(out.into_iter().skip(skip).collect())
    }

    #[allow(clippy::type_complexity)]
    fn merge_rows(&self) -> Result<Vec<(String, String, String, i64, String, String)>> {
        let mut statement = self.db.0.prepare(
            "SELECT request_id, session_id, target_ref, updated_at, changed_paths, live_sessions
             FROM integrations
             WHERE project_id = ?1 AND state = 'completed' AND live_sessions IS NOT NULL
               AND changed_paths IS NOT NULL AND instr(live_sessions, ?2) > 0
             ORDER BY updated_at",
        )?;
        let rows = statement
            .query_map(
                rusqlite::params![self.project, format!("\"{}\"", self.session)],
                |r| {
                    Ok((
                        r.get(0)?,
                        r.get(1)?,
                        r.get(2)?,
                        r.get(3)?,
                        r.get(4)?,
                        r.get(5)?,
                    ))
                },
            )?
            .collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    }
}
