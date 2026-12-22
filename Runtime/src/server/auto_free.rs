//! PL13: the scheduler for freeing merged workspaces (`crate::auto_free` has the
//! rules). One finished workspace looked at a minute, never in the runtime's first
//! five minutes, never while anything starts, merges, cleans, writes or operates on a
//! repository; the look is Workspace Cleanup's own preview (read only). With the
//! user's setting on and every rule met, the workspace goes through the cleanup's own
//! commit, which proves everything again and applies rule 3 to its fresh proof.

use super::*;
use crate::auto_free::{self, Freed, Seen};
use std::collections::{HashMap, HashSet};

mod room;

/// MG12b: how long after merging a workspace is freed while the user hasn't chosen,
/// and how long after they were told so the first one may go.
const DEFAULT_DAYS: i64 = 3;
const NOTICE: i64 = auto_free::DAY_MS;

/// The scheduler's state on the control loop.
pub(super) struct AutoFree {
    started: Instant,
    last_look: Option<Instant>,
    cursor: usize,
    /// What the last look at each finished workspace found.
    seen: HashMap<String, Seen>,
    /// Workspaces with a file open and unsaved in Noon (the app says which).
    unsaved: HashSet<String>,
    /// The app has said which since this runtime started: nothing is freed before.
    unsaved_reported: bool,
    /// The workspace being looked at or freed, and the reconciliation key a freeing
    /// holds (a look alone holds none, so merges and repository operations go on).
    running: Option<(String, Option<u64>)>,
    /// MG12b, review: the running freeing is no longer wanted (the user chose, opened a
    /// file of it or stopped the task it was for): its worker keeps the workspace.
    called_off: Arc<AtomicBool>,
    /// MG12b: the tasks waiting for a workspace to be freed at the worktree limit.
    pub(super) rooms: room::Rooms,
}
impl Default for AutoFree {
    fn default() -> Self {
        Self {
            started: Instant::now(),
            last_look: None,
            cursor: 0,
            seen: HashMap::new(),
            unsaved: HashSet::new(),
            unsaved_reported: false,
            running: None,
            called_off: Default::default(),
            rooms: Default::default(),
        }
    }
}

/// What earlier looks and merges established, for a look.
struct Mark {
    /// When a look first found it merged at `seen_head`.
    seen_since: Option<i64>,
    seen_head: Option<String>,
    /// Noon merged it (so a task without commits of its own still counts).
    noon_merged: bool,
}

/// What a look found, from its worker.
pub(super) struct Looked {
    session: Session,
    seen: Seen,
    freed: Option<Freed>,
    error: Option<String>,
}

fn metadata(db: &crate::database::Database, key: &str) -> Result<Option<String>> {
    Ok(db
        .0
        .query_row("SELECT value FROM metadata WHERE key=?1", [key], |r| {
            r.get(0)
        })
        .optional()?)
}
fn set_metadata(db: &crate::database::Database, key: &str, value: &str) -> Result<()> {
    db.0.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        [key, value],
    )?;
    Ok(())
}

fn millis(name: &str, default: u64) -> Duration {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var(name).ok().and_then(|v| v.parse::<u64>().ok()) {
        return Duration::from_millis(ms);
    }
    let _ = name;
    Duration::from_millis(default)
}

impl Server {
    /// The user's setting: None until chosen, Some(0) never, else days.
    fn auto_free_days(&self) -> Option<i64> {
        metadata(&self.db, "auto_free_days")
            .ok()
            .flatten()
            .and_then(|v| v.parse::<i64>().ok())
    }

    /// When the app first showed the user what Noon does while they haven't chosen.
    fn auto_free_told(&self) -> Result<Option<i64>> {
        Ok(metadata(&self.db, "auto_free_told")?.and_then(|v| v.parse::<i64>().ok()))
    }

    /// The days that hold now: the user's, else the default once they were told a day
    /// ago. None: nothing is freed.
    fn days_now(&self, now: i64) -> Result<Option<i64>> {
        Ok(match self.auto_free_days() {
            Some(days) => Some(days).filter(|d| *d > 0),
            None => self
                .auto_free_told()?
                .filter(|told| now - told >= NOTICE)
                .map(|_| DEFAULT_DAYS),
        })
    }

    /// `workspace.auto_free.get`, `.set {days}`, `.told` and `.unsaved {sessions}`.
    pub(super) fn auto_free_request(&mut self, request: &Request) -> Result<Value> {
        match request.method.as_str() {
            "workspace.auto_free.set" => {
                let days = request.params["days"]
                    .as_i64()
                    .context("days must be 0, 1, 3 or 7")?;
                if ![0, 1, 3, 7].contains(&days) {
                    bail!("days must be 0 (never), 1, 3 or 7");
                }
                if self.auto_free_days() != Some(days) {
                    self.call_off();
                }
                set_metadata(&self.db, "auto_free_days", &days.to_string())?;
            }
            "workspace.auto_free.unsaved" => {
                let sessions = request.params["sessions"]
                    .as_array()
                    .context("sessions must be a list")?;
                self.auto_free.unsaved = sessions
                    .iter()
                    .filter_map(|s| s.as_str().map(str::to_owned))
                    .collect();
                self.auto_free.unsaved_reported = true;
                if let Some((id, _)) = &self.auto_free.running {
                    if self.auto_free.unsaved.contains(id) {
                        self.call_off();
                    }
                }
            }
            "workspace.auto_free.told" => {
                if self.auto_free_told()?.is_none() {
                    let now = auto_free::now().to_string();
                    set_metadata(&self.db, "auto_free_told", &now)?;
                }
            }
            "workspace.auto_free.get" => {}
            _ => bail!("unknown method"),
        }
        let now = auto_free::now();
        let freed: Vec<Freed> = self
            .freed_list()?
            .into_iter()
            .filter(|f| now - f.at < auto_free::FREED_DAYS * auto_free::DAY_MS)
            .collect();
        let live: HashSet<String> = self
            .db
            .sessions()?
            .into_iter()
            .filter(|s| !s.archived)
            .map(|s| s.id)
            .collect();
        let seen: Vec<(&String, &Seen)> = self
            .auto_free
            .seen
            .iter()
            .filter(|(id, _)| live.contains(*id))
            .collect();
        Ok(json!({
            "days": self.auto_free_days(),
            "default_days": DEFAULT_DAYS,
            "told": self.auto_free_told()?.is_some(),
            "finished_bytes": seen.iter().filter_map(|(_, s)| s.bytes).sum::<u64>(),
            "finished": seen.len(),
            "can_free": seen.iter().filter(|(_, s)| s.can_free).count(),
            "kept": seen.iter().filter_map(|(id, s)| s.kept.as_ref().map(|k| json!({"session_id": id, "reason": k}))).collect::<Vec<_>>(),
            "freed": freed,
        }))
    }

    /// The running freeing keeps its workspace, unless its removal has begun.
    fn call_off(&self) {
        self.auto_free.called_off.store(true, Ordering::SeqCst);
    }

    fn freed_list(&self) -> Result<Vec<Freed>> {
        Ok(metadata(&self.db, "auto_freed")?
            .and_then(|raw| serde_json::from_str::<Vec<Freed>>(&raw).ok())
            .unwrap_or_default())
    }

    /// Something merges, cleans, writes or operates on a repository.
    fn busy(&self) -> bool {
        self.merging
            || !self.reconciling.is_empty()
            || !self.git_writes.is_empty()
            || !self.file_writes.is_empty()
            || self
                .repository_operations
                .values()
                .any(|o| o.thread.is_some())
    }

    /// The ended tasks whose workspace is there and was never cleaned.
    fn finished<'a>(&'a self, sessions: &'a [Session]) -> impl Iterator<Item = &'a Session> {
        sessions.iter().filter(|s| {
            matches!(
                s.state.as_str(),
                "stopped" | "exited" | "failed" | "interrupted"
            ) && !s.archived
                && s.base_commit.is_some()
                && !self.runners.contains_key(&s.id)
                && Path::new(&s.workspace).is_dir()
                && crate::workspace_cleanup_journal::status(&self.db.0, &s.id)
                    .is_ok_and(|c| c["kind"] == "not_requested")
        })
    }

    /// Called on every turn of the control loop; looks at most once a minute, or for a
    /// task waiting at the worktree limit.
    pub(super) fn auto_free_tick(&mut self) -> Result<()> {
        self.room_tick()?;
        if self.auto_free.running.is_some()
            || self.auto_free.started.elapsed()
                < millis("ATLAS_TEST_AUTO_FREE_START_MS", 5 * 60 * 1000)
        {
            return Ok(());
        }
        if self
            .auto_free
            .last_look
            .is_some_and(|at| at.elapsed() < millis("ATLAS_TEST_AUTO_FREE_EVERY_MS", 60 * 1000))
        {
            return Ok(());
        }
        // Never beside anything starting, merging, cleaning, writing or operating.
        let sessions = self.db.sessions()?;
        if self.busy()
            || sessions
                .iter()
                .any(|s| matches!(s.state.as_str(), "preparing" | "stopping"))
        {
            return Ok(());
        }
        let days = self.days_now(auto_free::now())?;
        // A workspace looked at lately waits (each look hashes its files), unless its
        // freeing may now be due.
        let relook = millis("ATLAS_TEST_AUTO_FREE_RELOOK_MS", 30 * 60 * 1000).as_millis() as i64;
        let now = auto_free::now();
        let mut candidates: Vec<Session> =
            self.finished(&sessions)
                .filter(|s| {
                    self.auto_free.seen.get(&s.id).is_none_or(|seen| {
                        now - seen.at >= relook || (days.is_some() && seen.can_free)
                    })
                })
                .cloned()
                .collect();
        self.auto_free.last_look = Some(Instant::now());
        if candidates.is_empty() {
            return Ok(());
        }
        candidates.sort_by(|a, b| a.id.cmp(&b.id));
        let session = candidates[self.auto_free.cursor % candidates.len()].clone();
        self.auto_free.cursor = self.auto_free.cursor.wrapping_add(1);
        self.look_into(session, false)
    }

    /// One look on a worker, which frees the workspace when it may go: its days have
    /// passed, or (`for_room`) a task needs its place.
    fn look_into(&mut self, session: Session, for_room: bool) -> Result<()> {
        let now = auto_free::now();
        let days = self.days_now(now)?;
        let Ok(files) = self.reconciliation_database.clone() else {
            return Ok(());
        };
        let repository = crate::repository_identity::load_record(&self.db.0, &session.project_id)?;
        // The latest Noon merge, and the look that first found it merged since it last
        // wasn't (a resumed task with new commits starts again); the later counts.
        let merged_at: Option<i64> = self.db.0.query_row(
            "SELECT MAX(updated_at) FROM integrations WHERE session_id=?1 AND state='completed'",
            [&session.id],
            |r| r.get(0),
        )?;
        // "<ms> <commit>": when a look first found it merged at that commit.
        let mark = metadata(&self.db, &format!("auto_free_merged:{}", session.id))?;
        let (seen_since, seen_head) = mark
            .as_deref()
            .and_then(|m| m.split_once(' '))
            .and_then(|(at, head)| Some((at.parse::<i64>().ok()?, head.to_owned())))
            .map_or((None, None), |(at, head)| (Some(at), Some(head)));
        let merged_since = match (merged_at, seen_since) {
            (Some(a), Some(b)) => Some(a.max(b)),
            (a, b) => a.or(b),
        };
        let free = (for_room
            || days.is_some_and(|days| auto_free::old_enough(&session, merged_since, days, now)))
            && self.auto_free.unsaved_reported
            && !self.auto_free.unsaved.contains(&session.id);
        // Only a freeing holds the workspace (as the user's own cleanup does).
        let key = free.then(|| {
            let key = u64::MAX - self.next_inspection;
            self.reconciling.insert(key, session.id.clone());
            key
        });
        self.auto_free.running = Some((session.id.clone(), key));
        let called_off = Arc::new(AtomicBool::new(false));
        self.auto_free.called_off = called_off.clone();
        // OG1: a merge seen outside Noon counts for the days, but only Noon's own
        // lets a task with no commits of its own go (as before).
        let noon_merged: bool = self.db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM integrations WHERE session_id=?1 AND state='completed' AND request_id NOT LIKE 'outside:%')",
            [&session.id],
            |r| r.get(0),
        )?;
        let data = self.dir.clone();
        let tx = self.tx.clone();
        std::thread::Builder::new()
            .name("atlas-auto-free".into())
            .spawn(move || {
                let looked = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    look(
                        session.clone(),
                        repository,
                        &data,
                        files,
                        Mark {
                            seen_since,
                            seen_head,
                            noon_merged,
                        },
                        free.then_some(&*called_off),
                    )
                }))
                .unwrap_or_else(|_| Looked {
                    session,
                    seen: Seen::default(),
                    freed: None,
                    error: Some("The look ended unexpectedly".into()),
                });
                let _ = tx.send(Message::AutoFree(Box::new(looked)));
            })?;
        Ok(())
    }

    /// A look's result: remembered for the totals; a freed workspace listed.
    pub(super) fn auto_free_done(&mut self, looked: Looked) -> Result<()> {
        if let Some((_, Some(key))) = self.auto_free.running.take() {
            self.reconciling.remove(&key);
        }
        let id = looked.session.id.clone();
        if let Some(error) = &looked.error {
            diag!("automatic freeing of {id}: {error}");
        }
        // The mark names the commit found merged: new commits (a resume's) start the
        // days again at their merge; a look refused or failed for a passing reason
        // changes nothing.
        if let (true, Some(since), Some(head)) = (
            looked.seen.eligible,
            looked.seen.merged_since,
            looked.seen.head.as_deref(),
        ) {
            set_metadata(
                &self.db,
                &format!("auto_free_merged:{id}"),
                &format!("{since} {head}"),
            )?;
        }
        if let Some(mut freed) = looked.freed {
            freed.for_task = self
                .auto_free
                .rooms
                .serving(&freed.project_id)
                .map(str::to_owned);
            let for_room = freed.for_task.is_some();
            let now = auto_free::now();
            let mut list: Vec<Freed> = self
                .freed_list()?
                .into_iter()
                .filter(|f| now - f.at < auto_free::FREED_DAYS * auto_free::DAY_MS)
                .collect();
            list.push(freed);
            set_metadata(&self.db, "auto_freed", &serde_json::to_string(&list)?)?;
            self.auto_free.seen.remove(&id);
            if for_room {
                self.room_made()?;
            }
        } else {
            self.auto_free.seen.insert(id, looked.seen);
        }
        Ok(())
    }
}

/// The worker: Workspace Cleanup's preview; with `free`, its commit with rule 3 on
/// the commit's own fresh proof.
fn look(
    session: Session,
    repository: crate::repository_identity::Repository,
    data: &Path,
    files: crate::workspace_reconciliation::DatabaseFiles,
    mark: Mark,
    free: Option<&AtomicBool>,
) -> Looked {
    let Mark {
        seen_since,
        seen_head,
        noon_merged,
    } = mark;
    let workspace = PathBuf::from(&session.workspace);
    let brought = auto_free::brought(data, &session.id);
    let mut seen = Seen {
        at: auto_free::now(),
        merged_since: seen_since,
        ..Default::default()
    };
    let preview = match crate::workspace_cleanup_preview::preview(
        session.clone(),
        repository.clone(),
        data,
        files.clone(),
        None,
    ) {
        Ok(preview) => preview,
        Err(error) => {
            return Looked {
                session,
                seen,
                freed: None,
                error: Some(error.to_string()),
            }
        }
    };
    seen.bytes = preview["workspace_bytes"].as_u64();
    if preview["eligible"] != true {
        seen.kept = preview["message"].as_str().map(str::to_owned);
        return Looked {
            session,
            seen,
            freed: None,
            error: None,
        };
    }
    seen.eligible = true;
    let head = preview["workspace_head"].as_str().map(str::to_owned);
    if head.is_none() || head != seen_head {
        seen.merged_since = Some(auto_free::now());
    }
    seen.head = head;
    // A task that committed nothing isn't merged work (a conversation, a task stopped
    // to come back to), unless Noon merged it: kept, for the user to free.
    if !noon_merged && preview["workspace_head"] == preview["base_commit"] {
        seen.kept = Some(
            "its task made no commits; free it in Workspace Cleanup when you're done with it"
                .into(),
        );
        return Looked {
            session,
            seen,
            freed: None,
            error: None,
        };
    }
    if let Some(kept) = auto_free::judge_ignored(&preview, &workspace, &brought) {
        seen.kept = Some(kept);
        return Looked {
            session,
            seen,
            freed: None,
            error: None,
        };
    }
    seen.can_free = true;
    let Some(called_off) = free else {
        return Looked {
            session,
            seen,
            freed: None,
            error: None,
        };
    };
    #[cfg(debug_assertions)]
    hold_for_test("ATLAS_TEST_AUTO_FREE_HOLD", &session.id, data);
    let text = |key: &str| preview[key].as_str().unwrap_or_default().to_owned();
    let request = crate::workspace_cleanup_journal::Request {
        version: 2,
        request_id: uuid::Uuid::new_v4().to_string(),
        confirmed: true,
        session_id: session.id.clone(),
        workspace: session.workspace.clone(),
        branch: session.branch.clone(),
        base_commit: text("base_commit"),
        expected_head: text("workspace_head"),
        target_ref: text("target_ref"),
        expected_target: text("target_commit"),
    };
    // Rule 3 on the commit's own fresh proof, and nothing using the workspace at that
    // moment: no process working in it or holding a file of it open (a terminal, a
    // dev server, an editor). The user's own cleanup asks them to close those.
    let admit = |fresh: &Value| {
        if called_off.load(Ordering::SeqCst) {
            return Some("its freeing was called off".into());
        }
        auto_free::judge_ignored(fresh, &workspace, &brought).or_else(|| {
            let using = match crate::workspace_holders::using(&workspace, 4) {
                Ok(using) => using,
                Err(error) => {
                    return Some(format!("which programs use it is unknown: {error:#}"));
                }
            };
            (!using.is_empty()).then(|| {
                let names: Vec<String> = using
                    .iter()
                    .map(|(pid, name)| format!("{name} ({pid})"))
                    .collect();
                format!("it is in use by {}", names.join(", "))
            })
        })
    };
    match crate::workspace_cleanup_journal::commit_with(
        session.clone(),
        repository,
        data,
        files,
        request,
        true,
        &crate::workspace_cleanup_journal::Consent {
            admit: &admit,
            wanted: &|| {
                #[cfg(debug_assertions)]
                hold_for_test("ATLAS_TEST_AUTO_FREE_HOLD_LAST", &session.id, data);
                !called_off.load(Ordering::SeqCst)
            },
        },
    ) {
        Ok(result) if matches!(result["kind"].as_str(), Some("removed" | "completed")) => {
            let freed = Freed {
                session_id: session.id.clone(),
                title: session
                    .title
                    .lines()
                    .next()
                    .unwrap_or_default()
                    .chars()
                    .take(120)
                    .collect(),
                project_id: session.project_id.clone(),
                bytes: seen.bytes,
                at: auto_free::now(),
                for_task: None,
            };
            Looked {
                session,
                seen,
                freed: Some(freed),
                error: None,
            }
        }
        Ok(result) => {
            seen.can_free = false;
            seen.kept = Some(
                result["message"]
                    .as_str()
                    .unwrap_or("Its freeing needs attention in Workspace Cleanup")
                    .to_owned(),
            );
            Looked {
                session,
                seen,
                freed: None,
                error: None,
            }
        }
        Err(error) => {
            // Called off, it may still go when it's asked for.
            seen.can_free = called_off.load(Ordering::SeqCst);
            seen.kept = (!seen.can_free).then(|| error.to_string());
            Looked {
                session,
                seen,
                freed: None,
                error: None,
            }
        }
    }
}

/// Tests change something here: between a workspace's look and its freeing, or right
/// before its first removal.
#[cfg(debug_assertions)]
fn hold_for_test(variable: &str, id: &str, data: &Path) {
    if std::env::var(variable).is_ok_and(|held| held == id) {
        let hold = data.join("auto-free-hold");
        let _ = std::fs::write(&hold, "");
        let until = Instant::now() + Duration::from_secs(10);
        while hold.exists() && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}
