//! AC1: the facts. One `Facts` per question, for one task (`session`) of one
//! project, reading the runtime's database and the project's code graph
//! read-only (1 s busy timeouts), `forecast.json` and `owners.json` beside
//! the code graph. Other projects' tasks are never
//! named; this task is never its own "other".
//!
//! Every answer carries `as_of` (Unix ms: the newest observation it rests on)
//! and `behind` (why it may be incomplete: no index yet, an index being
//! rebuilt, changes not indexed yet).

use crate::codegraph::facts as graph;
use crate::coordination::forecast::{self, Outcome, ProjectForecast};
use crate::database::{Database, Session};
use anyhow::{bail, Context, Result};
use base64::Engine as _;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::path::{Path, PathBuf};
use std::time::Duration;

mod depends;
mod gaps;
mod merges;
mod names;
mod patches;
pub use depends::Depends;
pub use gaps::Gaps;
pub use merges::{Arrived, Merged};
#[cfg(test)]
pub use names::short_title;
pub use patches::Patch;

/// Other tasks listed at most (the rest are counted).
pub const MAX_OTHERS: usize = 8;
/// A task's title: its first line, at most this many characters.
pub const TITLE_CHARS: usize = 60;
/// Systems named per task.
pub const MAX_SYSTEMS: usize = 3;
/// Files near another named at most.
pub const MAX_NEAR: usize = 16;
/// Shared paths named per pair.
pub const MAX_SHARED_PATHS: usize = 16;
/// Shared paths remembered per other task, to tell what is newly shared.
pub const KNOWN_PATHS: usize = 256;
/// Newly shared paths a delta names at most.
pub const NEWLY_SHARED: usize = 8;
/// Results a search returns at most.
pub const MAX_FIND: usize = 50;
/// The app's agent identities file is stored only under this size.
pub const NAMES_BYTES: u64 = 256 * 1024;

pub const NOT_INDEXED: &str = "Noon hasn't indexed this project yet";
pub const REBUILDING: &str = "Noon's index is being rebuilt";
pub const UNINDEXED: &str = "some changes aren't indexed yet";

/// A task as an agent is told about it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TaskRef {
    pub session: String,
    /// The one name the task and its agent go by, as the user sees it, in quotes:
    /// the user's name for it, else the title its agent gave the conversation,
    /// else its instructions' first line (at most 60 characters). A task with
    /// none is "the Codex task started at 10:42".
    pub name: String,
    pub provider: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct FileCounts {
    pub added: usize,
    pub modified: usize,
    pub deleted: usize,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct System {
    pub name: String,
    pub files: usize,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct LastTouch {
    pub path: String,
    /// `read`, `search` or `edit`.
    pub kind: String,
    pub at: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct OtherTask {
    #[serde(flatten)]
    pub task: TaskRef,
    /// MG9: what its user asked, when its name doesn't say it (`Facts::goal`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub goal: Option<String>,
    /// `working`, `waiting for input`, `in review` or `ended`.
    pub state: &'static str,
    pub files: FileCounts,
    pub systems: Vec<System>,
    pub last_touch: Option<LastTouch>,
    pub live: bool,
}

/// `own`: this task's changed files and the systems they're in (AC3's
/// `noon_status`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Own {
    pub files: FileCounts,
    pub systems: Vec<System>,
    pub as_of: i64,
    pub behind: Option<String>,
}

/// `others`: the project's other tasks, live first, then newest.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Others {
    pub tasks: Vec<OtherTask>,
    /// How many there are (`tasks` lists at most `MAX_OTHERS`).
    pub total: usize,
    pub as_of: i64,
    pub behind: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Changed {
    pub task: TaskRef,
    /// `added`, `modified` or `deleted`.
    pub status: String,
    pub observed_at: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Touched {
    pub task: TaskRef,
    pub kind: String,
    pub at: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Working {
    pub task: TaskRef,
    /// `working`, `waiting for input`, `in review` (`state_of`).
    pub state: &'static str,
    pub last_touch: Option<LastTouch>,
}

/// AF1: a journal edit counts this long. The change list catches up within
/// seconds, so an older edit it doesn't list was undone or merged.
pub const RECENT_EDIT_MS: i64 = 60_000;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct NearFile {
    pub path: String,
    pub by: TaskRef,
    /// How `by` changed `path` (`deleted` included).
    pub status: String,
    /// `imports` (the asked file imports it) or `imported_by`.
    pub direction: &'static str,
    pub via: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Conflict {
    pub with: TaskRef,
    pub kinds: Vec<String>,
}

/// `file`: what is known about one path, from the other live tasks.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct FileFacts {
    pub path: String,
    pub changed_by: Vec<Changed>,
    pub touched_by: Vec<Touched>,
    /// AF1: each other live task's newest edit of the file in the activity
    /// journal within `RECENT_EDIT_MS`, newest first, ahead of the change
    /// list (seconds behind) and of presence (the last file only).
    pub edited_by: Vec<Touched>,
    /// AF1: the other live tasks and the file each last touched, so a
    /// "nobody changed it" answer says who is still working, and on what.
    pub working: Vec<Working>,
    pub near: Vec<NearFile>,
    pub conflicts: Vec<Conflict>,
    pub gaps: Gaps,
    pub as_of: i64,
    pub behind: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct SharedPaths {
    pub count: usize,
    pub top: Vec<String>,
}

/// A forecast as the facts tell it: `clean`, `conflicts` (with how many files
/// and those kept), `unavailable` (why) or `pending`.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Forecast {
    pub result: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub count: Option<usize>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub paths: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct SharedWith {
    pub task: TaskRef,
    pub paths: SharedPaths,
    /// Files one of the two deleted and the other changed.
    pub delete_modify: usize,
    pub forecast: Forecast,
}

/// This task's place in the suggested merge order (CO7).
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct MergePlace {
    /// In the first set: merges cleanly into the branch and with the others there.
    pub first: bool,
    /// Its position (1-based) among the running tasks the order knows.
    pub position: usize,
    pub of: usize,
    /// Merged after these, it conflicts with them (files each).
    pub conflicts_with: Vec<(TaskRef, usize)>,
    /// Running tasks the order couldn't place.
    pub unranked: Vec<TaskRef>,
}

/// `shared`: what this task shares with each other live task.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Shared {
    pub with: Vec<SharedWith>,
    /// Its forecast against the project's branch.
    pub target: Forecast,
    pub merge_order: Option<MergePlace>,
    pub gaps: Gaps,
    pub as_of: i64,
    pub behind: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct FoundFile {
    pub path: String,
    pub system: Option<String>,
    pub changed_by: Vec<TaskRef>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct FoundSystem {
    pub name: String,
    /// The live tasks that changed its files, with how many.
    pub changed_by: Vec<(TaskRef, usize)>,
}

/// `find`: files and systems whose names contain the query.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Found {
    pub query: String,
    pub files: Vec<FoundFile>,
    pub systems: Vec<FoundSystem>,
    pub gaps: Gaps,
    pub as_of: i64,
    pub behind: Option<String>,
}

/// What an agent was last told (AC2's `told.json` `known`): the other live
/// tasks and their states, the paths it shares, each pair's forecast result.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Known {
    #[serde(default)]
    pub tasks: BTreeMap<String, String>,
    /// The paths shared with each other live task (at most `KNOWN_PATHS` each,
    /// in path order).
    #[serde(default)]
    pub shared: BTreeMap<String, BTreeSet<String>>,
    #[serde(default)]
    pub forecast: BTreeMap<String, String>,
    /// PA3: the dependencies known (`other|theirs`, MG5): a file another task
    /// changed that this task's changes import, or that imports them.
    #[serde(default)]
    pub depends: BTreeSet<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct NewlyShared {
    pub path: String,
    pub with: TaskRef,
}

/// `since`: what changed since `Known`, and what is known now.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Delta {
    pub started: Vec<TaskRef>,
    pub ended: Vec<TaskRef>,
    pub shared: Vec<NewlyShared>,
    /// Pairs whose forecast turned to conflicts.
    pub conflicts: Vec<TaskRef>,
    /// PA3: dependencies newly true, at most `NEWLY_DEPENDS`.
    pub depends: Vec<Depends>,
    /// PA1: merges this task's copy predates that it wasn't told about yet
    /// (filled by the hook, which remembers what it told).
    pub merged: Vec<Merged>,
    /// PA7: what the user's update brought into this task's branch, untold
    /// (filled by the hook).
    pub arrived: Option<Arrived>,
    pub known: Known,
    pub as_of: i64,
    pub behind: Option<String>,
}

impl Delta {
    /// AC2's prompt hook says nothing when nothing changed.
    #[cfg_attr(not(test), allow(dead_code))]
    pub fn is_empty(&self) -> bool {
        self.started.is_empty()
            && self.ended.is_empty()
            && self.shared.is_empty()
            && self.conflicts.is_empty()
            && self.depends.is_empty()
            && self.merged.is_empty()
            && self.arrived.is_none()
    }
}

/// The facts of one task's project.
pub struct Facts {
    data: PathBuf,
    project: String,
    session: String,
    db: Database,
    /// The project's sessions, newest first, archived ones included (as the
    /// coordination read knows them).
    sessions: Vec<Session>,
    now: i64,
    /// How long a read waits for a writer (the runtime, the indexer).
    wait: Duration,
    /// The tasks of other projects whose copies are among `sessions` (MG5 review).
    parents: HashMap<String, Session>,
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as i64)
}

/// The task's state as an agent is told it.
pub fn state_of(session: &Session) -> &'static str {
    if !is_live(session) {
        "ended"
    } else if session.agent_state.as_deref() == Some("review") {
        "in review"
    } else if session.attention
        || matches!(session.agent_state.as_deref(), Some("approval" | "ready"))
    {
        "waiting for input"
    } else {
        "working"
    }
}

pub fn is_live(session: &Session) -> bool {
    matches!(session.state.as_str(), "preparing" | "running" | "stopping")
}

/// "HH:MM", local time, of a Unix ms instant.
fn clock(ms: i64) -> String {
    crate::platform::local_time(ms / 1000).map_or("--:--".into(), |(h, m)| format!("{h:02}:{m:02}"))
}

pub fn decode_path(file_id: &str) -> Option<String> {
    let raw = base64::engine::general_purpose::STANDARD
        .decode(file_id)
        .ok()?;
    Some(String::from_utf8_lossy(&raw).into_owned())
}

pub fn encode_path(path: &str) -> String {
    base64::engine::general_purpose::STANDARD.encode(path.as_bytes())
}

fn lossy(path: &[u8]) -> String {
    String::from_utf8_lossy(path).into_owned()
}

fn forecast_of(outcome: Option<&Outcome>) -> Forecast {
    match outcome {
        None => Forecast {
            result: "pending".into(),
            count: None,
            paths: Vec::new(),
            reason: None,
        },
        Some(Outcome::Clean) => Forecast {
            result: "clean".into(),
            count: None,
            paths: Vec::new(),
            reason: None,
        },
        Some(Outcome::Conflicts { count, paths, .. }) => Forecast {
            result: "conflicts".into(),
            count: Some(*count),
            paths: paths.iter().map(|(p, _)| lossy(p)).collect(),
            reason: None,
        },
        Some(Outcome::Unavailable(reason)) => Forecast {
            result: "unavailable".into(),
            count: None,
            paths: Vec::new(),
            reason: Some(reason.clone()),
        },
    }
}

/// AF1: the newest `edit` record of `file_id` per session in the activity
/// journal at or after `since`, newest first.
fn recent_edits(
    conn: &rusqlite::Connection,
    file_id: &str,
    since: i64,
) -> Result<Vec<(String, i64)>> {
    let mut statement = conn.prepare_cached(
        "SELECT session_id, max(json_extract(data,'$.at')) AS at FROM activity \
         WHERE json_extract(data,'$.kind')='edit' AND json_extract(data,'$.file_id')=?1 \
         AND json_extract(data,'$.at')>=?2 GROUP BY session_id ORDER BY at DESC",
    )?;
    let rows = statement.query_map(rusqlite::params![file_id, since], |r| {
        Ok((r.get(0)?, r.get(1)?))
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

impl Facts {
    /// The facts of `session`'s project, read from the data folder. A task
    /// of another project is refused.
    pub fn open(data: &Path, project: &str, session: &str) -> Result<Facts> {
        Self::open_waiting(data, project, session, Duration::from_secs(1))
    }

    /// `open`, its reads waiting at most `wait` for a writer (a hook's
    /// deadline is shorter than the tools' second).
    pub fn open_waiting(
        data: &Path,
        project: &str,
        session: &str,
        wait: Duration,
    ) -> Result<Facts> {
        let db = Database::open_read_only(&data.join("atlas.sqlite3"))?;
        db.0.busy_timeout(wait)?;
        let (sessions, elsewhere): (Vec<Session>, Vec<Session>) = db
            .sessions()?
            .into_iter()
            .partition(|s| s.project_id == project);
        let copied: BTreeSet<&str> = sessions
            .iter()
            .filter_map(|s| s.copy_of.as_deref())
            .collect();
        let parents = elsewhere
            .into_iter()
            .filter(|s| copied.contains(s.id.as_str()))
            .map(|s| (s.id.clone(), s))
            .collect();
        if !sessions.iter().any(|s| s.id == session) {
            bail!("no task {session} in project {project}");
        }
        Ok(Facts {
            data: data.to_path_buf(),
            project: project.to_owned(),
            session: session.to_owned(),
            db,
            sessions,
            now: now_ms(),
            wait,
            parents,
        })
    }

    fn project_dir(&self) -> PathBuf {
        crate::architecture::jobs::project_directory(&self.data, &self.project)
    }

    /// The project's code graph; one that can't be read (another schema, a
    /// damaged file) answers as none: the facts still come from the database.
    fn store(&self) -> Option<crate::codegraph::store::Store> {
        graph::open(&self.project_dir(), self.wait).ok().flatten()
    }

    fn session(&self, id: &str) -> Option<&Session> {
        self.sessions.iter().find(|s| s.id == id)
    }

    /// The other tasks still running.
    fn live_others(&self) -> BTreeSet<String> {
        self.sessions
            .iter()
            .filter(|s| s.id != self.session && is_live(s))
            .map(|s| s.id.clone())
            .collect()
    }

    /// Why an answer may be incomplete, from the base and the named tasks'
    /// stale rows.
    fn behind(
        &self,
        store: Option<&crate::codegraph::store::Store>,
        stale: bool,
    ) -> Result<Option<String>> {
        let Some(store) = store else {
            return Ok(Some(NOT_INDEXED.into()));
        };
        Ok(match graph::base_status(store)?.as_deref() {
            None => Some(NOT_INDEXED.into()),
            Some("building" | "stale") => Some(REBUILDING.into()),
            _ if stale => Some(UNINDEXED.into()),
            _ => None,
        })
    }

    fn forecast(&self) -> Option<ProjectForecast> {
        let path = self.project_dir().join(forecast::FILE);
        let metadata = std::fs::symlink_metadata(&path).ok()?;
        if !metadata.is_file() || metadata.len() > 2 * forecast::FILE_BYTES as u64 {
            return None;
        }
        let value: Value = serde_json::from_slice(&std::fs::read(path).ok()?).ok()?;
        forecast::from_file_json(&value)
    }

    /// Each map entity's name by id (`owners.json`).
    fn owner_names(&self) -> HashMap<String, String> {
        let path = self.project_dir().join(crate::architecture::jobs::OWNERS);
        let readable = std::fs::symlink_metadata(&path).is_ok_and(|m| {
            m.is_file() && m.len() <= (crate::architecture::jobs::OWNERS_BYTES + 64 * 1024) as u64
        });
        if !readable {
            return HashMap::new();
        }
        std::fs::read(path)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
            .and_then(|v| v.get("names").and_then(Value::as_object).cloned())
            .map(|names| {
                names
                    .into_iter()
                    .filter_map(|(id, name)| Some((id, name.as_str()?.to_owned())))
                    .collect()
            })
            .unwrap_or_default()
    }

    /// This task's own changes, by system.
    pub fn own(&self) -> Result<Own> {
        let Some(store) = self.store() else {
            return Ok(Own {
                files: FileCounts::default(),
                systems: Vec::new(),
                as_of: self.now,
                behind: Some(NOT_INDEXED.into()),
            });
        };
        let overlay = graph::overlays(&store, std::slice::from_ref(&self.session))?
            .remove(&self.session)
            .unwrap_or_default();
        let owners = self.owner_names();
        let systems = if overlay.added + overlay.modified + overlay.deleted > 0 {
            graph::systems(&store, &self.session, MAX_SYSTEMS, &mut HashMap::new())?
        } else {
            Vec::new()
        };
        Ok(Own {
            files: FileCounts {
                added: overlay.added,
                modified: overlay.modified,
                deleted: overlay.deleted,
            },
            systems: systems
                .into_iter()
                .map(|(owner, files)| System {
                    name: match owner {
                        Some(owner) => owners
                            .get(&owner)
                            .cloned()
                            .unwrap_or_else(|| "a system".into()),
                        None => "files outside any system".into(),
                    },
                    files,
                })
                .collect(),
            as_of: overlay.listed_at.unwrap_or(self.now),
            behind: self.behind(Some(&store), overlay.stale > 0)?,
        })
    }

    /// Who else is on this project: at most `MAX_OTHERS`, live first, then
    /// newest; archived tasks aren't named.
    pub fn others(&self) -> Result<Others> {
        let store = self.store();
        let mut listed: Vec<&Session> = self
            .sessions
            .iter()
            .filter(|s| s.id != self.session && !s.archived)
            .collect();
        listed.sort_by(|a, b| {
            is_live(b)
                .cmp(&is_live(a))
                .then(b.created_at.cmp(&a.created_at))
        });
        let total = listed.len();
        listed.truncate(MAX_OTHERS);
        let ids: Vec<String> = listed.iter().map(|s| s.id.clone()).collect();
        let overlays = match &store {
            Some(store) => graph::overlays(store, &ids)?,
            None => BTreeMap::new(),
        };
        let touches = crate::presence::all_here(&self.db.0)?;
        let owners = if overlays
            .values()
            .any(|o| o.added + o.modified + o.deleted > 0)
        {
            self.owner_names()
        } else {
            HashMap::new()
        };
        let mut as_of = 0;
        let mut stale = false;
        let mut tasks = Vec::new();
        let mut folders = HashMap::new();
        for session in listed {
            let overlay = overlays.get(&session.id).cloned().unwrap_or_default();
            stale |= overlay.stale > 0;
            as_of = as_of.max(overlay.listed_at.unwrap_or(0));
            // ND4's grouping (the footprint's rule, read in a few queries).
            let grouped = match &store {
                Some(store) if overlay.added + overlay.modified + overlay.deleted > 0 => {
                    graph::systems(store, &session.id, MAX_SYSTEMS, &mut folders)?
                }
                _ => Vec::new(),
            };
            let systems = grouped
                .into_iter()
                .map(|(owner, files)| System {
                    name: match owner {
                        Some(owner) => owners
                            .get(&owner)
                            .cloned()
                            .unwrap_or_else(|| "a system".into()),
                        None => "files outside any system".into(),
                    },
                    files,
                })
                .collect();
            let last_touch = touches.get(&session.id).and_then(|t| {
                as_of = as_of.max(t.at);
                Some(LastTouch {
                    path: decode_path(&t.file_id)?,
                    kind: t.kind.clone(),
                    at: t.at,
                })
            });
            tasks.push(OtherTask {
                task: self.task_ref(session),
                goal: self.goal(session),
                state: state_of(session),
                files: FileCounts {
                    added: overlay.added,
                    modified: overlay.modified,
                    deleted: overlay.deleted,
                },
                systems,
                last_touch,
                live: is_live(session),
            });
        }
        let behind = if tasks.is_empty() {
            None
        } else {
            self.behind(store.as_ref(), stale)?
        };
        Ok(Others {
            tasks,
            total,
            as_of: if as_of == 0 { self.now } else { as_of },
            behind,
        })
    }

    /// MG6: those of `names` another running task has changed, but none of `but`.
    pub fn contested(&self, names: &[String], but: &[String]) -> Result<Vec<String>> {
        let others = self.live_others();
        if names.is_empty() || others.is_empty() {
            return Ok(Vec::new());
        }
        let Some(store) = self.store() else {
            return Ok(Vec::new());
        };
        let mut found = Vec::new();
        for name in names.iter().filter(|n| !but.contains(n)) {
            if !graph::changes(&store, name.as_bytes(), &others)?.is_empty() {
                found.push(name.clone());
            }
        }
        Ok(found)
    }

    /// What the other live tasks did with one repository-relative path.
    pub fn file(&self, path: &str) -> Result<FileFacts> {
        let others = self.live_others();
        let touches = crate::presence::all_here(&self.db.0)?;
        let id = encode_path(path);
        let mut as_of = 0;
        let mut touched_by = Vec::new();
        for (session, touch) in &touches {
            if others.contains(session) && touch.file_id == id {
                as_of = as_of.max(touch.at);
                touched_by.push(Touched {
                    task: self.task_ref_of(session),
                    kind: touch.kind.clone(),
                    at: touch.at,
                });
            }
        }
        touched_by.sort_by(|a, b| b.at.cmp(&a.at));
        let mut edited_by = Vec::new();
        for (session, at) in recent_edits(&self.db.0, &id, self.now - RECENT_EDIT_MS)? {
            if others.contains(&session) {
                as_of = as_of.max(at);
                edited_by.push(Touched {
                    task: self.task_ref_of(&session),
                    kind: "edit".into(),
                    at,
                });
            }
        }
        let working = others
            .iter()
            .map(|session| Working {
                task: self.task_ref_of(session),
                state: self
                    .sessions
                    .iter()
                    .find(|s| &s.id == session)
                    .map_or("working", state_of),
                last_touch: touches.get(session).and_then(|t| {
                    Some(LastTouch {
                        path: decode_path(&t.file_id)?,
                        kind: t.kind.clone(),
                        at: t.at,
                    })
                }),
            })
            .collect();
        let store = self.store();
        let mut facts = FileFacts {
            path: path.to_owned(),
            changed_by: Vec::new(),
            touched_by,
            edited_by,
            working,
            near: Vec::new(),
            conflicts: Vec::new(),
            gaps: Gaps::default(),
            as_of: 0,
            behind: None,
        };
        let mut stale = false;
        if let Some(store) = &store {
            facts.gaps = self.gaps(store)?;
            for change in graph::changes(store, path.as_bytes(), &others)? {
                as_of = as_of.max(change.observed_at);
                stale |= change.stale;
                facts.changed_by.push(Changed {
                    task: self.task_ref_of(&change.session),
                    status: change.status,
                    observed_at: change.observed_at,
                });
            }
            for near in graph::near(store, &self.session, path.as_bytes(), &others, MAX_NEAR)? {
                facts.near.push(NearFile {
                    path: lossy(&near.path),
                    by: self.task_ref_of(&near.by),
                    status: near.status.clone(),
                    direction: near.direction,
                    via: near.via.iter().map(|p| lossy(p)).collect(),
                });
            }
            if let Some(forecast) = self.forecast() {
                for ((a, b), outcome) in &forecast.pairs {
                    let other = match (a == &self.session, b == &self.session) {
                        (true, false) => b,
                        (false, true) => a,
                        _ => continue,
                    };
                    if !others.contains(other) {
                        continue;
                    }
                    if let Outcome::Conflicts { paths, .. } = outcome {
                        if let Some((_, kinds)) =
                            paths.iter().find(|(p, _)| p.as_slice() == path.as_bytes())
                        {
                            as_of = as_of.max(forecast.computed_at);
                            facts.conflicts.push(Conflict {
                                with: self.task_ref_of(other),
                                kinds: kinds.clone(),
                            });
                        }
                    }
                }
            }
        }
        facts.behind = self.behind(store.as_ref(), stale)?;
        facts.as_of = if as_of == 0 { self.now } else { as_of };
        Ok(facts)
    }

    /// What this task shares with each other live task (the coordination
    /// read, without definitions), each pair's forecast, its forecast against
    /// the branch and its place in the merge order.
    pub fn shared(&self) -> Result<Shared> {
        let store = self.store();
        let others = self.live_others();
        let forecast = self.forecast();
        let mut shared = Shared {
            with: Vec::new(),
            target: forecast_of(forecast.as_ref().and_then(|f| f.targets.get(&self.session))),
            merge_order: None,
            gaps: Gaps::default(),
            as_of: 0,
            behind: None,
        };
        let Some(store) = store else {
            shared.behind = Some(NOT_INDEXED.into());
            shared.as_of = self.now;
            return Ok(shared);
        };
        shared.gaps = self.gaps(&store)?;
        let mut stale = false;
        let overlays = graph::overlays(
            &store,
            &std::iter::once(self.session.clone())
                .chain(others.iter().cloned())
                .collect::<Vec<_>>(),
        )?;
        let mut as_of = overlays
            .values()
            .filter_map(|o| o.listed_at)
            .max()
            .unwrap_or(0);
        // CO1's pairs, from this task's side (the coordination read's own
        // rules: every shared path counted, the first 16 in path order).
        for (other, (count, top, delete_modify)) in
            graph::shared_with(&store, &self.session, &others, MAX_SHARED_PATHS)?
        {
            stale |= overlays.get(&other).is_some_and(|o| o.stale > 0);
            let key = if self.session < other {
                (self.session.clone(), other.clone())
            } else {
                (other.clone(), self.session.clone())
            };
            shared.with.push(SharedWith {
                task: self.task_ref_of(&other),
                paths: SharedPaths {
                    count,
                    top: top.iter().map(|p| lossy(p)).collect(),
                },
                delete_modify,
                forecast: forecast_of(forecast.as_ref().and_then(|f| f.pairs.get(&key))),
            });
        }
        stale |= overlays.get(&self.session).is_some_and(|o| o.stale > 0);
        if let Some(forecast) = &forecast {
            as_of = as_of.max(forecast.computed_at);
            let mut live = others.clone();
            live.insert(self.session.clone());
            if let Some(order) = forecast::merge_order_of(forecast, &live) {
                let of = order.first.len() + order.then.len();
                let unranked = order.unknown.iter().map(|s| self.task_ref_of(s)).collect();
                if let Some(index) = order.first.iter().position(|s| s == &self.session) {
                    shared.merge_order = Some(MergePlace {
                        first: true,
                        position: index + 1,
                        of,
                        conflicts_with: Vec::new(),
                        unranked,
                    });
                } else if let Some(index) = order.then.iter().position(|(s, _)| s == &self.session)
                {
                    shared.merge_order = Some(MergePlace {
                        first: false,
                        position: order.first.len() + index + 1,
                        of,
                        conflicts_with: order.then[index]
                            .1
                            .iter()
                            .filter_map(|(with, count)| {
                                Some((self.task_ref_of(with.as_ref()?), *count))
                            })
                            .collect(),
                        unranked,
                    });
                }
            }
        }
        shared.behind = self.behind(Some(&store), stale)?;
        shared.as_of = if as_of == 0 { self.now } else { as_of };
        Ok(shared)
    }

    /// Files whose path, and systems whose name, contain `query` (ASCII case
    /// ignored), with the live tasks that changed them; at most `limit` (50) of each.
    pub fn find(&self, query: &str, limit: usize) -> Result<Found> {
        let limit = limit.clamp(1, MAX_FIND);
        let query = query.trim();
        let mut found = Found {
            query: query.to_owned(),
            files: Vec::new(),
            systems: Vec::new(),
            gaps: Gaps::default(),
            as_of: self.now,
            behind: None,
        };
        let store = self.store();
        let Some(store) = store else {
            found.behind = Some(NOT_INDEXED.into());
            return Ok(found);
        };
        found.gaps = self.gaps(&store)?;
        if query.is_empty() {
            found.behind = self.behind(Some(&store), false)?;
            return Ok(found);
        }
        let others = self.live_others();
        let owners = self.owner_names();
        let mut as_of = 0;
        for file in graph::find_files(&store, query, limit)? {
            let changes = graph::changes(&store, &file.path, &others)?;
            as_of = changes.iter().map(|c| c.observed_at).fold(as_of, i64::max);
            found.files.push(FoundFile {
                path: lossy(&file.path),
                system: file.owner.as_ref().and_then(|o| owners.get(o).cloned()),
                changed_by: changes
                    .iter()
                    .map(|c| self.task_ref_of(&c.session))
                    .collect(),
            });
        }
        let lowered = query.to_ascii_lowercase();
        let mut matching: Vec<(String, String)> = graph::owners(&store)?
            .into_iter()
            .filter_map(|id| {
                let name = owners.get(&id)?;
                name.to_ascii_lowercase()
                    .contains(&lowered)
                    .then(|| (id, name.clone()))
            })
            .collect();
        matching.sort_by(|a, b| a.1.len().cmp(&b.1.len()).then(a.1.cmp(&b.1)));
        matching.truncate(limit);
        let ids: Vec<String> = matching.iter().map(|(id, _)| id.clone()).collect();
        let changed = graph::owners_changed(&store, &ids, &others)?;
        for (id, name) in matching {
            let mut by: Vec<(TaskRef, usize)> = changed
                .get(&id)
                .into_iter()
                .flatten()
                .map(|(session, files)| (self.task_ref_of(session), *files))
                .collect();
            by.sort_by(|a, b| b.1.cmp(&a.1));
            found.systems.push(FoundSystem {
                name,
                changed_by: by,
            });
        }
        found.behind = self.behind(Some(&store), false)?;
        if as_of > 0 {
            found.as_of = as_of;
        }
        Ok(found)
    }

    /// What is known now, to compare with what the agent was told.
    pub fn known(&self) -> Result<(Known, Shared)> {
        let shared = self.shared()?;
        let mut known = Known::default();
        let others = self.live_others();
        for session in &self.sessions {
            if others.contains(&session.id) {
                known
                    .tasks
                    .insert(session.id.clone(), state_of(session).to_owned());
            }
        }
        // Every shared path, per task (to a bound), not only each pair's first.
        if let Some(store) = self.store() {
            for (other, (_, paths, _)) in
                graph::shared_with(&store, &self.session, &others, KNOWN_PATHS)?
            {
                known
                    .shared
                    .insert(other, paths.iter().map(|p| lossy(p)).collect());
            }
        }
        for with in &shared.with {
            known
                .forecast
                .insert(with.task.session.clone(), with.forecast.result.clone());
        }
        known.depends = self.depends_now()?.into_iter().map(|(k, _)| k).collect();
        Ok((known, shared))
    }

    /// What changed since `told`: tasks started or ended, paths newly shared
    /// with a task (each path per task), pairs whose forecast turned to
    /// conflicts.
    pub fn since(&self, told: &Known) -> Result<Delta> {
        let (known, shared) = self.known()?;
        let started = known
            .tasks
            .keys()
            .filter(|s| !told.tasks.contains_key(*s))
            .map(|s| self.task_ref_of(s))
            .collect();
        let ended = told
            .tasks
            .keys()
            .filter(|s| !known.tasks.contains_key(*s))
            .map(|s| self.task_ref_of(s))
            .collect();
        let mut newly = Vec::new();
        'tasks: for (other, paths) in &known.shared {
            let before = told.shared.get(other);
            for path in paths {
                if before.is_some_and(|b| b.contains(path)) {
                    continue;
                }
                if newly.len() == NEWLY_SHARED {
                    break 'tasks;
                }
                newly.push(NewlyShared {
                    path: path.clone(),
                    with: self.task_ref_of(other),
                });
            }
        }
        let conflicts = known
            .forecast
            .iter()
            .filter(|(s, r)| {
                r.as_str() == "conflicts"
                    && told.forecast.get(*s).map(String::as_str) != Some("conflicts")
            })
            .map(|(s, _)| self.task_ref_of(s))
            .collect();
        let depends = self.newly_depends(told)?;
        Ok(Delta {
            started,
            ended,
            shared: newly,
            conflicts,
            depends,
            merged: Vec::new(),
            arrived: None,
            known,
            as_of: shared.as_of,
            behind: shared.behind,
        })
    }
}

/// `atlas-runtime facts --data-dir D --project P --session S
/// <others | file PATH | shared | find QUERY [LIMIT] | since>`: prints the
/// answer's JSON (`since` reads the told `Known` on standard input). Internal:
/// a debugging and test entry point (PROTOCOL).
pub fn cli() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(2).collect();
    let mut data = None;
    let mut project = None;
    let mut session = None;
    let mut rest = Vec::new();
    let mut iter = args.into_iter();
    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--data-dir" => data = iter.next(),
            "--project" => project = iter.next(),
            "--session" => session = iter.next(),
            _ => rest.push(arg),
        }
    }
    let usage = "usage: atlas-runtime facts --data-dir D --project P --session S <others|file PATH|shared|find QUERY [LIMIT]|since>";
    let (Some(data), Some(project), Some(session)) = (data, project, session) else {
        bail!(usage);
    };
    let facts = Facts::open(Path::new(&data), &project, &session)?;
    let value = match rest
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        ["others"] => serde_json::to_value(facts.others()?)?,
        ["file", path] => serde_json::to_value(facts.file(path)?)?,
        ["shared"] => serde_json::to_value(facts.shared()?)?,
        ["find", query] => serde_json::to_value(facts.find(query, 10)?)?,
        ["find", query, limit] => {
            serde_json::to_value(facts.find(query, limit.parse().context("a limit is a number")?)?)?
        }
        ["since"] => {
            let told: Known =
                serde_json::from_reader(std::io::stdin()).context("the told Known on stdin")?;
            serde_json::to_value(facts.since(&told)?)?
        }
        _ => bail!(usage),
    };
    println!("{}", serde_json::to_string(&value)?);
    Ok(())
}
