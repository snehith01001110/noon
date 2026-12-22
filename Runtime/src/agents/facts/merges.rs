//! PA1: the merges this task's copy predates (it was running when each was
//! made, and hasn't taken them since), and what each touched of its work.
//! Read from the merge journal's `changed_paths` and `live_sessions`
//! (`merge_news`), the code graph and the activity journal; no Git runs here.
//! Bounded: the newest `RECENT` merges are read, merges already told are
//! skipped before anything is decoded, and a note checks one path by its
//! encoded name.
//!
//! MG7: a move of the branch that no task's landing made (`branch_moves`) is read
//! beside the merges, and the moves an agent hasn't heard of are one piece of news.

use super::{Facts, TaskRef};
use anyhow::Result;
use base64::Engine;
use serde::Serialize;
use std::collections::BTreeSet;

/// At most this many merges are told about at once (the newest).
pub const MAX_MERGES: usize = 4;
/// The merges read at all: the newest this many the task was running for.
const RECENT: usize = 16;
/// A file read or edited this recently counts as what the task works from.
pub const LOOKED_MS: i64 = 10 * 60 * 1000;

/// MG2 review: a branch that moved and wasn't read since holds back its landings'
/// news for at most this long (a runtime that stopped reading mustn't silence it).
const UNREAD: std::time::Duration = std::time::Duration::from_secs(30);
/// A landing is found, and which tasks lack it, up to this long before its row's time.
const RECORDING_MS: i64 = 2_000;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Merged {
    /// The merge's request id: what `told.json` remembers.
    pub request: String,
    /// MG7: the ids of the earlier moves told with this one.
    pub earlier: Vec<String>,
    /// The task that was merged; none for commits no task landed.
    pub task: Option<TaskRef>,
    /// MG7: how many commits the branch gained by no task's landing.
    pub commits: usize,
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
    /// Merged files this task read or edited in the last ten minutes (the
    /// activity journal) and didn't change: what it is working from.
    pub looked_at: Vec<String>,
}

impl Merged {
    /// Whether it is this task's merge.
    pub fn is(&self, session: &str) -> bool {
        self.task.as_ref().is_some_and(|t| t.session == session)
    }

    /// Everything it tells of.
    pub fn requests(&self) -> impl Iterator<Item = &String> {
        std::iter::once(&self.request).chain(&self.earlier)
    }

    /// What happened: "“X” was merged into main", "main gained 8 commits" (MG7).
    pub fn event(&self) -> String {
        match &self.task {
            Some(task) => format!("{} was merged into {}", task.name, self.branch),
            None => format!("{} gained {}", self.branch, self.gained()),
        }
    }

    /// "8 commits".
    pub fn gained(&self) -> String {
        let what = if self.commits == 1 {
            "commit"
        } else {
            "commits"
        };
        format!("{} {what}", self.commits)
    }

    /// Whether the merge touched any of this task's work.
    pub fn touches(&self) -> bool {
        !(self.changed.is_empty()
            && self.imports.is_empty()
            && self.imported_by.is_empty()
            && self.looked_at.is_empty())
    }
}

/// PA7: the files that arrived in this task's branch when the user updated
/// it from the project's branch (the newest update).
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Arrived {
    /// The update's merge commit: what `told.json` remembers.
    pub id: String,
    pub branch: String,
    pub at: i64,
    /// How many files arrived.
    pub files: usize,
    /// The first few of them, in path order.
    pub named: Vec<String>,
}

/// At most this many of the arrived files are kept for the text.
const ARRIVED_NAMED: usize = 3;

/// One merge journal row, or moves of the branch, this task was running for.
struct Row {
    request: String,
    earlier: Vec<String>,
    /// The task merged; none for a move.
    session: Option<String>,
    commits: usize,
    target: String,
    at: i64,
    /// The JSON lists of what each changed (`merge_news`).
    paths: Vec<String>,
}

/// `rows`, oldest first, with a branch's moves as one in the newest's place (MG7).
fn joined(rows: Vec<Row>) -> Vec<Row> {
    let mut out: Vec<Row> = Vec::new();
    for mut row in rows.into_iter().rev() {
        let moves = |r: &&mut Row| r.session.is_none() && r.target == row.target;
        match out.iter_mut().find(moves) {
            Some(all) if row.session.is_none() => {
                all.earlier.push(row.request);
                all.commits += row.commits;
                all.paths.append(&mut row.paths);
            }
            _ => out.push(row),
        }
    }
    out.reverse();
    out
}

impl Facts {
    /// The merges this task's copy predates and `told` doesn't hold, oldest
    /// first, at most `MAX_MERGES` (the newest), with what each touched of
    /// this task's work.
    pub fn merges(&self, told: &BTreeSet<String>) -> Result<Vec<Merged>> {
        let mut rows = self.merge_rows()?;
        rows.retain(|r| !told.contains(&r.request));
        let rows = joined(rows);
        let skip = rows.len().saturating_sub(MAX_MERGES);
        let rows: Vec<Row> = rows.into_iter().skip(skip).collect();
        if rows.is_empty() {
            return Ok(Vec::new());
        }
        let store = self.store();
        let looked = self.looked_at()?;
        let mut out = Vec::new();
        for row in rows {
            let pairs = row.paths.iter().flat_map(|paths| {
                serde_json::from_str::<Vec<(String, String)>>(paths).unwrap_or_default()
            });
            let mut raw = BTreeSet::new();
            let mut files = 0;
            for (status, path) in pairs {
                if status == "more" {
                    files += path.parse::<usize>().unwrap_or(0);
                    continue;
                }
                if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(path) {
                    raw.insert(bytes);
                }
            }
            files += raw.len();
            let touched = match &store {
                Some(store) => crate::codegraph::merge_touch::touched(store, &self.session, &raw)?,
                None => Default::default(),
            };
            let lossy = |paths: &[Vec<u8>]| -> Vec<String> {
                paths
                    .iter()
                    .map(|p| String::from_utf8_lossy(p).into_owned())
                    .collect()
            };
            let looked_at: Vec<Vec<u8>> = looked
                .iter()
                .filter(|p| {
                    raw.contains(*p)
                        && !touched.changed.contains(*p)
                        && !touched.imports.contains(*p)
                        && !touched.imported_by.contains(*p)
                })
                .cloned()
                .collect();
            out.push(self.merged_of(&row, files, &touched, &looked_at, &lossy));
        }
        Ok(out)
    }

    /// Whether a merge this copy predates isn't in `told` (one read, nothing
    /// decoded): what a tool call checks before anything costlier.
    pub fn untold_merge(&self, told: &BTreeSet<String>) -> Result<bool> {
        Ok(self
            .merge_rows()?
            .iter()
            .any(|r| !told.contains(&r.request)))
    }

    /// The merges this copy predates that changed `path`, oldest first (the
    /// file's own encoded name looked for in each; nothing else decoded or
    /// counted: `files` is 0 and the touched lists are empty).
    pub fn merges_of(&self, path: &str) -> Result<Vec<Merged>> {
        let needle = format!(
            "\"{}\"",
            base64::engine::general_purpose::STANDARD.encode(path.as_bytes())
        );
        let none = crate::codegraph::merge_touch::Touched::default();
        let lossy = |_: &[Vec<u8>]| Vec::new();
        let mut rows = self.merge_rows()?;
        rows.retain(|r| r.paths.iter().any(|paths| paths.contains(&needle)));
        Ok(joined(rows)
            .iter()
            .map(|r| self.merged_of(r, 0, &none, &[], &lossy))
            .collect())
    }

    fn merged_of(
        &self,
        row: &Row,
        files: usize,
        touched: &crate::codegraph::merge_touch::Touched,
        looked_at: &[Vec<u8>],
        lossy: &dyn Fn(&[Vec<u8>]) -> Vec<String>,
    ) -> Merged {
        Merged {
            request: row.request.clone(),
            earlier: row.earlier.clone(),
            task: row.session.as_ref().map(|id| self.task_ref_of(id)),
            commits: row.commits,
            branch: row
                .target
                .strip_prefix("refs/heads/")
                .unwrap_or(&row.target)
                .to_owned(),
            at: row.at,
            files,
            changed: lossy(&touched.changed),
            imports: lossy(&touched.imports),
            imported_by: lossy(&touched.imported_by),
            looked_at: lossy(looked_at),
        }
    }

    /// PA7: what the user's last update brought into this task's branch,
    /// unless `told` holds it.
    pub fn arrived(&self, told: &BTreeSet<String>) -> Result<Option<Arrived>> {
        let value: Option<String> = rusqlite::OptionalExtension::optional(self.db.0.query_row(
            "SELECT value FROM metadata WHERE key = ?1",
            [format!("update_news:{}", self.session)],
            |r| r.get(0),
        ))?;
        let Some(value) = value else {
            return Ok(None);
        };
        let news: serde_json::Value = serde_json::from_str(&value).unwrap_or_default();
        let Some(id) = news["id"].as_str() else {
            return Ok(None);
        };
        if told.contains(&format!("update:{id}")) {
            return Ok(None);
        }
        let mut files = 0;
        let mut named = Vec::new();
        for pair in news["paths"].as_array().into_iter().flatten() {
            let (Some(status), Some(path)) = (pair[0].as_str(), pair[1].as_str()) else {
                continue;
            };
            if status == "more" {
                files += path.parse::<usize>().unwrap_or(0);
                continue;
            }
            files += 1;
            if named.len() < ARRIVED_NAMED {
                if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(path) {
                    named.push(String::from_utf8_lossy(&bytes).into_owned());
                }
            }
        }
        if files == 0 {
            return Ok(None);
        }
        Ok(Some(Arrived {
            id: id.to_owned(),
            branch: news["branch"]
                .as_str()
                .unwrap_or("the project's branch")
                .to_owned(),
            at: news["at"].as_i64().unwrap_or(0),
            files,
            named,
        }))
    }

    /// The files this task read or edited in the last `LOOKED_MS`.
    fn looked_at(&self) -> Result<BTreeSet<Vec<u8>>> {
        let mut statement = self.db.0.prepare_cached(
            "SELECT DISTINCT json_extract(data,'$.file_id') FROM activity
             WHERE session_id = ?1 AND json_extract(data,'$.kind') IN ('read','edit')
               AND json_extract(data,'$.at') >= ?2 AND json_extract(data,'$.file_id') IS NOT NULL",
        )?;
        let ids = statement
            .query_map(rusqlite::params![self.session, self.now - LOOKED_MS], |r| {
                r.get::<_, String>(0)
            })?;
        let mut paths = BTreeSet::new();
        for id in ids {
            if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(id?) {
                paths.insert(bytes);
            }
        }
        Ok(paths)
    }

    /// MG2 review: when this task's branch last moved (Unix ms), if that was within
    /// `UNREAD` and the runtime hasn't read the branch since
    /// (`merge_news::updated`): it may hold a landing by now, so the news recorded
    /// before the move waits for the next call instead of being said and wrong (the
    /// call that ran `git merge main` is the first to ask). Two small files and a row
    /// read, no Git; a branch with no loose ref (packed, a reftable) isn't held.
    fn unread_move(&self) -> Result<Option<i64>> {
        let Some(session) = self.sessions.iter().find(|s| s.id == self.session) else {
            return Ok(None);
        };
        let loose = || -> Option<(i64, String)> {
            let own =
                crate::architecture::watch::own_git_dir(std::path::Path::new(&session.workspace))?;
            let common = std::fs::read_to_string(own.join("commondir")).ok()?;
            let path = own
                .join(common.trim())
                .join("refs/heads")
                .join(&session.branch);
            let moved = std::fs::symlink_metadata(&path).ok()?.modified().ok()?;
            if moved.elapsed().is_ok_and(|age| age >= UNREAD) {
                return None;
            }
            let at = moved.duration_since(std::time::UNIX_EPOCH).ok()?;
            Some((at.as_millis() as i64, std::fs::read_to_string(&path).ok()?))
        };
        let Some((moved, commit)) = loose() else {
            return Ok(None);
        };
        let read: Option<String> = rusqlite::OptionalExtension::optional(self.db.0.query_row(
            "SELECT value FROM metadata WHERE key = ?1",
            [crate::merge_news::branch_read(&self.session)],
            |r| r.get(0),
        ))?;
        Ok((read.as_deref() != Some(commit.trim())).then_some(moved))
    }

    /// The newest `RECENT` completed merges this task was running for (and
    /// hasn't taken since) and the moves it was (MG7), oldest first. A journal
    /// without PA1's columns or MG7's table (an older runtime's data) has none.
    fn merge_rows(&self) -> Result<Vec<Row>> {
        let mut rows = self.rows_of(&format!(
            "SELECT request_id, target_ref, updated_at, changed_paths, live_sessions, session_id, 0
             FROM integrations
             WHERE project_id = ?1 AND state = 'completed' AND live_sessions IS NOT NULL
               AND changed_paths IS NOT NULL AND instr(live_sessions, ?2) > 0
             ORDER BY updated_at DESC LIMIT {RECENT}"
        ))?;
        rows.extend(self.rows_of(
            "SELECT request_id, target_ref, updated_at, changed_paths, live_sessions, NULL, commits
             FROM branch_moves
             WHERE project_id = ?1 AND NOT dropped AND instr(live_sessions, ?2) > 0
             ORDER BY updated_at DESC, rowid DESC",
        )?);
        rows.reverse();
        // Both lists were newest first; a landing and a move seen at once stay in order.
        rows.sort_by_key(|r| r.at);
        if !rows.is_empty() {
            if let Some(moved) = self.unread_move()? {
                rows.retain(|r| r.at - RECORDING_MS > moved);
            }
        }
        Ok(rows)
    }

    fn rows_of(&self, sql: &str) -> Result<Vec<Row>> {
        let read = || -> Result<Vec<Row>> {
            let mut statement = self.db.0.prepare_cached(sql)?;
            let mut rows = Vec::new();
            for row in statement.query_map(
                rusqlite::params![self.project, format!("\"{}\"", self.session)],
                |r| {
                    Ok((
                        Row {
                            request: r.get(0)?,
                            earlier: Vec::new(),
                            target: r.get(1)?,
                            at: r.get(2)?,
                            paths: vec![r.get(3)?],
                            session: r.get(5)?,
                            commits: r.get::<_, i64>(6)? as usize,
                        },
                        r.get::<_, String>(4)?,
                    ))
                },
            )? {
                let (row, live) = row?;
                let live: Vec<String> = serde_json::from_str(&live).unwrap_or_default();
                if live.contains(&self.session) && row.session.as_ref() != Some(&self.session) {
                    rows.push(row);
                }
            }
            Ok(rows)
        };
        match read() {
            Err(error)
                if ["no such column", "no such table"]
                    .iter()
                    .any(|known| format!("{error:#}").contains(known)) =>
            {
                Ok(Vec::new())
            }
            other => other,
        }
    }
}
