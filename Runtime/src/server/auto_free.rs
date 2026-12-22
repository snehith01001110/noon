//! PL13: the scheduler for freeing merged workspaces (`crate::auto_free` has the
//! rules). One finished workspace looked at a minute, never in the runtime's first
//! minute, never while anything starts, merges, cleans, writes or operates on a
//! repository; the look is Workspace Cleanup's own preview (read only). With the
//! user's setting on and every rule met, the workspace goes through the cleanup's own
//! commit, which proves everything again and applies rule 3 to its fresh proof.

use super::*;
use crate::auto_free::{self, Freed, Seen, When};
use std::collections::{HashMap, HashSet};
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};

/// The scheduler's state on the control loop.
pub(super) struct AutoFree {
    started: Instant,
    /// The user is removing a task: looks and sweeps let them go first.
    pub(super) asked: Option<Instant>,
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
    /// The last look freed or removed something: the next one follows soon.
    progress: bool,
    /// The running freeing is no longer wanted (the user chose, or opened a file of it):
    /// asked once more right before its first removal.
    called_off: Arc<AtomicBool>,
}
impl Default for AutoFree {
    fn default() -> Self {
        Self {
            started: Instant::now(),
            last_look: None,
            asked: None,
            cursor: 0,
            seen: HashMap::new(),
            unsaved: HashSet::new(),
            unsaved_reported: false,
            running: None,
            progress: false,
            called_off: Default::default(),
        }
    }
}

/// What earlier looks and merges established, for a look.
struct Mark {
    /// When a look first found it merged at `seen_head`.
    seen_since: Option<i64>,
    seen_head: Option<String>,
    /// A task without commits of its own still counts: Noon merged it, or the
    /// user removed it.
    without_commits: bool,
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
    fn auto_free_when(&self) -> When {
        // Unreadable: nothing is deleted on a guess.
        match metadata(&self.db, "auto_free_days") {
            Ok(stored) => When::read(stored.as_deref()),
            Err(_) => When::Never,
        }
    }

    /// WL3: the tasks whose agents Noon ends by quitting, with the time, so
    /// they can be resumed for a day.
    pub(super) fn note_quit(&self) {
        let now = auto_free::now();
        let before = self.quit_ended();
        let mut noted = before.clone();
        noted.retain(|_, at| now - *at < auto_free::DAY_MS);
        noted.extend(self.runners.keys().map(|id| (id.clone(), now)));
        if noted == before {
            return;
        }
        let noted = serde_json::to_string(&noted).unwrap_or_default();
        if let Err(error) = set_metadata(&self.db, "quit_ended", &noted) {
            diag!("noting the tasks this quit ends: {error:#}");
        }
    }
    fn quit_ended(&self) -> HashMap<String, i64> {
        metadata(&self.db, "quit_ended")
            .ok()
            .flatten()
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_default()
    }
    pub(super) fn auto_free_yield(&mut self) {
        self.auto_free.asked = Some(Instant::now());
    }
    pub(super) fn auto_free_resume(&mut self) {
        self.auto_free.asked = None;
    }
    /// A swept task that stays, and why (looked at again later).
    pub(super) fn auto_free_kept(&mut self, id: &str, why: &str) {
        self.auto_free.seen.insert(
            id.to_owned(),
            Seen {
                at: auto_free::now(),
                kept: Some(why.to_owned()),
                ..Default::default()
            },
        );
        self.auto_free.progress = true;
    }
    /// Tasks whose records are gone: nothing here names them either.
    pub(super) fn auto_free_forget(&mut self, ids: &[String]) -> Result<()> {
        for id in ids {
            self.auto_free.seen.remove(id);
        }
        self.auto_free.progress = true;
        let mut listed = self.freed_list()?;
        let before = listed.len();
        listed.retain(|freed| !ids.contains(&freed.session_id));
        if listed.len() != before {
            set_metadata(&self.db, "auto_freed", &serde_json::to_string(&listed)?)?;
        }
        let mut quit = self.quit_ended();
        let before = quit.len();
        quit.retain(|id, _| !ids.contains(id));
        if quit.len() != before {
            set_metadata(&self.db, "quit_ended", &serde_json::to_string(&quit)?)?;
        }
        Ok(())
    }

    /// `workspace.auto_free.get`, `.set {days}` or `{at_once: true}`, and `.unsaved {sessions}`.
    pub(super) fn auto_free_request(&mut self, request: &Request) -> Result<Value> {
        match request.method.as_str() {
            "workspace.auto_free.set" => {
                let before = self.auto_free_when();
                let stored = if request.params["at_once"] == true {
                    "merged".to_owned()
                } else {
                    let days = request.params["days"]
                        .as_i64()
                        .context("days must be 0, 1, 3 or 7")?;
                    if ![0, 1, 3, 7].contains(&days) {
                        bail!("days must be 0 (never), 1, 3 or 7");
                    }
                    days.to_string()
                };
                set_metadata(&self.db, "auto_free_days", &stored)?;
                if self.auto_free_when() != before {
                    self.call_off();
                }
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
            _ => {}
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
        let when = self.auto_free_when();
        Ok(json!({
            "at_once": when == When::Merged,
            "days": match when {
                When::Merged => None,
                When::Never => Some(0),
                When::Days(days) => Some(days),
            },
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

    /// Called on every turn of the control loop; does something at most once a minute,
    /// or every few seconds while there is something to free.
    pub(super) fn auto_free_tick(&mut self) -> Result<()> {
        if self.auto_free.running.is_some()
            || self
                .auto_free
                .asked
                .is_some_and(|at| at.elapsed() < Duration::from_secs(60))
            || self.auto_free.started.elapsed() < millis("ATLAS_TEST_AUTO_FREE_START_MS", 60 * 1000)
        {
            return Ok(());
        }
        let pace = if self.auto_free.progress {
            3 * 1000
        } else {
            60 * 1000
        };
        if self
            .auto_free
            .last_look
            .is_some_and(|at| at.elapsed() < millis("ATLAS_TEST_AUTO_FREE_EVERY_MS", pace))
        {
            return Ok(());
        }
        // Never beside anything starting, merging, cleaning, writing or operating.
        let sessions = self.db.sessions()?;
        if self.merging
            || !self.reconciling.is_empty()
            || !self.git_writes.is_empty()
            || !self.file_writes.is_empty()
            || self
                .repository_operations
                .values()
                .any(|o| o.thread.is_some())
            || sessions
                .iter()
                .any(|s| matches!(s.state.as_str(), "preparing" | "stopping"))
        {
            return Ok(());
        }
        self.auto_free.last_look = Some(Instant::now());
        self.auto_free.progress = false;
        let when = self.auto_free_when();
        let quit = self.quit_ended();
        let now = auto_free::now();
        // A workspace looked at lately waits (each look hashes its files), unless
        // it ended or was merged since, or its freeing is now due.
        let relook = millis("ATLAS_TEST_AUTO_FREE_RELOOK_MS", 30 * 60 * 1000).as_millis() as i64;
        let mut candidates: Vec<(Session, Option<Mark>, bool)> = Vec::new();
        for s in sessions {
            if !matches!(
                s.state.as_str(),
                "stopped" | "exited" | "failed" | "interrupted"
            ) || self.runners.contains_key(&s.id)
            {
                continue;
            }
            let seen = self.auto_free.seen.get(&s.id);
            let stale = seen.is_none_or(|seen| now - seen.at >= relook);
            let folder = std::fs::symlink_metadata(&s.workspace).is_ok();
            // WL5: a removed task with no folder (freed, never created, deleted by
            // hand) leaves no record, registration or branch, unless the branch
            // holds work. A copy goes with its task.
            if s.archived && !folder {
                let with_task = s
                    .copy_of
                    .as_ref()
                    .is_some_and(|task| self.db.session(task).is_ok());
                // Its copies' folders go first, each with the cleanup's own proof.
                let copies = crate::copies::of(&self.db.0, &s.id)?
                    .iter()
                    .any(|copy| std::fs::symlink_metadata(&copy.workspace).is_ok());
                if stale && !with_task && !copies && self.discards.idle() {
                    candidates.push((s, None, true));
                }
                continue;
            }
            if s.base_commit.is_none()
                || !Path::new(&s.workspace).is_dir()
                || !crate::workspace_cleanup_journal::status(&self.db.0, &s.id)
                    .is_ok_and(|c| c["kind"] == "not_requested")
            {
                continue;
            }
            // The latest Noon merge, and the look that first found it merged since it
            // last wasn't (a resumed task with new commits starts again); the later
            // counts. OG1: a merge seen outside Noon counts for the days, but only
            // Noon's own lets a task with no commits of its own go.
            let (merged_at, noon_merged): (Option<i64>, bool) = self.db.0.query_row(
                "SELECT MAX(updated_at), COALESCE(MAX(request_id NOT LIKE 'outside:%'),0) FROM integrations WHERE session_id=?1 AND state='completed'",
                [&s.id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            // "<ms> <commit>": when a look first found it merged at that commit.
            let mark = metadata(&self.db, &format!("auto_free_merged:{}", s.id))?;
            let (seen_since, seen_head) = mark
                .as_deref()
                .and_then(|m| m.split_once(' '))
                .and_then(|(at, head)| Some((at.parse::<i64>().ok()?, head.to_owned())))
                .map_or((None, None), |(at, head)| (Some(at), Some(head)));
            let merged_since = merged_at.max(seen_since);
            // A copy ends, and can be resumed, with its task.
            let task = s
                .copy_of
                .as_ref()
                .and_then(|task| self.db.session(task).ok());
            let judged = task.as_ref().unwrap_or(&s);
            // What the user removed goes whatever the setting, if it holds nothing.
            let free = (s.archived
                || auto_free::due(
                    judged,
                    merged_since,
                    when,
                    quit.get(&judged.id).copied(),
                    now,
                ))
                && self.auto_free.unsaved_reported
                && !self.auto_free.unsaved.contains(&s.id);
            let seen_at = seen.map_or(i64::MIN, |seen| seen.at);
            let news = s.ended_at.is_some_and(|at| at > seen_at)
                || merged_at.is_some_and(|at| at > seen_at);
            if stale || news || free && seen.is_some_and(|seen| seen.can_free) {
                let mark = Mark {
                    seen_since,
                    seen_head,
                    without_commits: noon_merged || s.archived,
                };
                candidates.push((s, Some(mark), free));
            }
        }
        if candidates.is_empty() {
            return Ok(());
        }
        candidates.sort_by(|a, b| a.0.id.cmp(&b.0.id));
        let chosen = self.auto_free.cursor % candidates.len();
        self.auto_free.cursor = self.auto_free.cursor.wrapping_add(1);
        let (session, mark, free) = candidates.swap_remove(chosen);
        let Some(mark) = mark else {
            self.auto_free.progress = true;
            if let Err(error) = self.sweep(&session.id) {
                self.auto_free_kept(&session.id, &format!("{error:#}"));
            }
            return Ok(());
        };
        let Ok(files) = self.reconciliation_database.clone() else {
            return Ok(());
        };
        let repository = crate::repository_identity::load_record(&self.db.0, &session.project_id)?;
        // Only a freeing holds the workspace (as the user's own cleanup does).
        let key = free.then(|| {
            let key = u64::MAX - self.next_inspection;
            self.reconciling.insert(key, session.id.clone());
            key
        });
        self.auto_free.running = Some((session.id.clone(), key));
        let called_off = Arc::new(AtomicBool::new(false));
        self.auto_free.called_off = called_off.clone();
        let data = self.dir.clone();
        let tx = self.tx.clone();
        std::thread::Builder::new()
            .name("atlas-auto-free".into())
            .spawn(move || {
                let looked = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    let free = free.then_some(&*called_off);
                    look(session.clone(), repository, &data, files, mark, free)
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
        if let Some(freed) = looked.freed {
            let now = auto_free::now();
            let mut list: Vec<Freed> = self
                .freed_list()?
                .into_iter()
                .filter(|f| now - f.at < auto_free::FREED_DAYS * auto_free::DAY_MS)
                .collect();
            list.push(freed);
            set_metadata(&self.db, "auto_freed", &serde_json::to_string(&list)?)?;
            self.auto_free.seen.remove(&id);
            self.auto_free.progress = true;
            // The user removed this task: its record goes with its workspace. With
            // a copy still kept it stays, and the sweep above takes both later.
            if looked.session.archived {
                if let Err(error) = self.delete_task(&id) {
                    diag!("removed task {id}: its record stays for now: {error:#}");
                }
            }
        } else {
            self.auto_free.seen.insert(id, looked.seen);
        }
        Ok(())
    }
}

/// The worker: Workspace Cleanup's preview; with `free` (set when it is called off), its
/// commit with rule 3 on the commit's own fresh proof.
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
        without_commits,
    } = mark;
    let workspace = PathBuf::from(&session.workspace);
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
    if !without_commits && preview["workspace_head"] == preview["base_commit"] {
        seen.kept =
            Some("its task made no commits; remove the task when you're done with it".into());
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
    // Nothing uses the workspace at that moment: no process works in it or holds a
    // file of it open (a terminal, a dev server, an editor). The user's own cleanup
    // asks them to close those.
    let admit = |_: &Value| {
        if called_off.load(Ordering::SeqCst) {
            return Some("its freeing was called off".into());
        }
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
            // Called off, it may still go when it's wanted again.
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
