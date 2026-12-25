//! PL13: the scheduler for freeing merged workspaces (`crate::auto_free` has the
//! rules). One finished workspace looked at a minute, never in the runtime's first
//! minute, never while anything starts, merges, cleans, writes or operates on a
//! repository. The look only reads (`workspace_loss::standing`). With the user's
//! setting on and every rule met, the workspace goes as a removed task's does
//! (`free_by_itself`), judged again under the project's lock.

use super::*;
use crate::auto_free::{self, Freed, Seen, When};
use crate::workspace_loss::Made;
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
    /// When each was last looked at in this runtime: the longest ago goes first.
    tried: HashMap<String, Instant>,
    /// What the last look at each finished workspace found, kept in the metadata
    /// too (`finished.rs`), so a restart knows it.
    pub(super) seen: HashMap<String, Seen>,
    pub(super) restored: bool,
    /// Workspaces with a file open and unsaved in Noon (the app says which).
    unsaved: HashSet<String>,
    /// The app has said which since this runtime started: nothing is freed before.
    unsaved_reported: bool,
    /// The workspace being looked at or freed. A look holds nothing, so merges and
    /// repository operations go on; a freeing holds the workspace as a removal does.
    running: Option<String>,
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
            tried: HashMap::new(),
            seen: HashMap::new(),
            restored: false,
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
    /// What its missing files say. A half-deleted one is finished off (NL2).
    made: Made,
    /// The user removed the task (a copy's too).
    removed: bool,
    /// A removed task, or a copy of one, without a folder: its records and branch are
    /// left. A task goes whole once none of its copies is left (`sweep`).
    bare: bool,
    sweep: bool,
    /// Its folder is missing, and this Noon never had it (NL7).
    away: bool,
    /// Where an earlier removal left its branch.
    left: Option<String>,
}

/// What a look found, from its worker.
pub(super) struct Looked {
    session: Session,
    seen: Seen,
    /// It may go now: the branch its work is in (None: a removed task's, which only
    /// has to hold nothing).
    free: Option<Option<String>>,
    /// NL5: a removed task without a folder that holds nothing.
    sweep: bool,
    /// Only its branch was left, and somebody went on with it: it is theirs now.
    taken: bool,
    error: Option<String>,
}

pub(super) fn metadata(db: &crate::database::Database, key: &str) -> Result<Option<String>> {
    Ok(db
        .0
        .query_row("SELECT value FROM metadata WHERE key=?1", [key], |r| {
            r.get(0)
        })
        .optional()?)
}
pub(super) fn set_metadata(db: &crate::database::Database, key: &str, value: &str) -> Result<()> {
    db.0.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        [key, value],
    )?;
    Ok(())
}

pub(super) fn millis(name: &str, default: u64) -> Duration {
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
    /// The next look follows soon: there is something new to look at.
    pub(super) fn auto_free_soon(&mut self) {
        self.auto_free.progress = true;
    }
    pub(super) fn auto_free_yield(&mut self) {
        self.auto_free.asked = Some(Instant::now());
    }
    pub(super) fn auto_free_resume(&mut self) {
        self.auto_free.asked = None;
    }
    fn kept_as(&mut self, id: &str, code: &str, why: &str) {
        let mut seen = self.auto_free.seen.get(id).cloned().unwrap_or_default();
        seen.at = auto_free::now();
        seen.can_free = false;
        seen.kept = Some(why.trim_start_matches("Kept: ").to_owned());
        seen.code = Some(code.into());
        seen.removed = self.db.session(id).is_ok_and(|s| self.is_removed(&s));
        self.remember_look(id, seen);
        self.auto_free.progress = true;
    }
    /// The user removed this task, or the task whose copy it is.
    pub(super) fn is_removed(&self, session: &Session) -> bool {
        let task = session.copy_of.as_ref();
        session.archived
            || task
                .and_then(|task| self.db.session(task).ok())
                .is_some_and(|task| task.archived)
    }
    /// Tasks whose records are gone: nothing here names them either.
    pub(super) fn auto_free_forget(&mut self, ids: &[String]) -> Result<()> {
        for id in ids {
            self.auto_free.seen.remove(id);
            self.auto_free.tried.remove(id);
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
            "workspace.auto_free.keep" => self.keep_finished(&request.params)?,
            "workspace.auto_free.unsaved" => {
                let sessions = request.params["sessions"]
                    .as_array()
                    .context("sessions must be a list")?;
                self.auto_free.unsaved = sessions
                    .iter()
                    .filter_map(|s| s.as_str().map(str::to_owned))
                    .collect();
                self.auto_free.unsaved_reported = true;
                if let Some(id) = &self.auto_free.running {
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
        self.restore_looks()?;
        let seen: Vec<(&String, &Seen)> = self.auto_free.seen.iter().collect();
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
            "tasks": self.finished_tasks()?,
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
        self.strays_may_go();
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
        self.strays_tick()?;
        // First what no task answers for, a project at a time (NL7).
        if self.leftovers_tick()? {
            self.auto_free.progress = true;
            return Ok(());
        }
        self.auto_free.progress = false;
        self.restore_looks()?;
        let when = self.auto_free_when();
        let quit = self.quit_ended();
        let now = auto_free::now();
        // A workspace looked at lately waits (each look hashes its files), unless
        // it ended or was merged since, or its freeing is now due.
        let relook = relook();
        let mut candidates: Vec<(Session, Mark, bool)> = Vec::new();
        for s in sessions {
            if !matches!(
                s.state.as_str(),
                "stopped" | "exited" | "failed" | "interrupted"
            ) || self.runners.contains_key(&s.id)
            {
                continue;
            }
            let seen = self.auto_free.seen.get(&s.id);
            // What was found before the user removed it says nothing about what stays now.
            let removed = self.is_removed(&s);
            let stale = seen.is_none_or(|seen| {
                now >= seen.again.unwrap_or(seen.at.saturating_add(relook))
                    || removed && !seen.removed
            });
            let folder = std::fs::symlink_metadata(&s.workspace).is_ok();
            // WL5: a removed task with no folder (freed, never created, deleted by
            // hand) leaves no record, registration or branch, unless the branch
            // holds work. A copy goes with its task.
            if removed && !folder {
                let with_task = s
                    .copy_of
                    .as_ref()
                    .is_some_and(|task| self.db.session(task).is_ok());
                // Its copies go first, each looked at by itself.
                let gone =
                    |id: &str| crate::workspace_cleanup_journal::fully_removed(&self.db.0, id);
                let mut copies = false;
                for copy in crate::copies::of(&self.db.0, &s.id)? {
                    copies |= !gone(&copy.id)?;
                }
                if gone(&s.id)? {
                    // Freed already: its record goes with its last copy.
                    if !with_task && !copies && self.discards.idle() {
                        if let Err(error) = self.delete_task(&s.id, None) {
                            diag!("removed task {}: its record stays for now: {error:#}", s.id);
                        }
                    }
                    continue;
                }
                if stale && self.discards.idle() {
                    let mark = Mark {
                        seen_since: None,
                        seen_head: None,
                        without_commits: true,
                        made: self.made(&s)?,
                        removed: true,
                        bare: true,
                        sweep: !with_task && !copies,
                        away: metadata(&self.db, &format!("{}{}", super::leftovers::AWAY, s.id))?
                            .is_some(),
                        left: self.left_at(&s.id)?,
                    };
                    candidates.push((s, mark, true));
                }
                continue;
            }
            let status = crate::workspace_cleanup_journal::status(&self.db.0, &s.id);
            let status = status.as_ref().ok().and_then(|c| c["kind"].as_str());
            let half = status == Some("needs_attention");
            // NL4: a creation that failed may have left its branch without a folder.
            let made = self.made(&s)?;
            // A removed task of a version that didn't record where it started is judged by
            // its commits and files as any other: nothing else would show it.
            let there = (s.base_commit.is_some() || removed) && Path::new(&s.workspace).is_dir();
            if made == Made::Whole && !there || !half && status != Some("not_requested") {
                continue;
            }
            let unfinished = made == Made::Unfinished;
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
            let merged_since = merged_at
                .max(seen_since)
                .max(s.ended_at.filter(|_| unfinished));
            // A copy ends, and can be resumed, with its task.
            let task = s
                .copy_of
                .as_ref()
                .and_then(|task| self.db.session(task).ok());
            let judged = task.as_ref().unwrap_or(&s);
            // What the user removed goes whatever the setting, if it holds nothing.
            let free = (removed
                || half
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
                    without_commits: noon_merged || removed || half || unfinished,
                    made,
                    removed,
                    bare: false,
                    sweep: false,
                    away: false,
                    left: None,
                };
                candidates.push((s, mark, free));
            }
        }
        if candidates.is_empty() {
            return Ok(());
        }
        // Those never looked at first, one soon after the other: the list of finished
        // tasks says what each holds.
        // Then the one whose turn was the longest ago, so that none waits for ever.
        let known = &self.auto_free;
        let new = candidates
            .iter()
            .filter(|(s, ..)| !known.seen.contains_key(&s.id));
        let more = new.count() > 1;
        candidates.sort_by_cached_key(|(s, ..)| {
            let at = known.seen.get(&s.id).map(|seen| seen.at);
            (known.tried.get(&s.id).copied(), at, s.id.clone())
        });
        self.auto_free.progress |= more;
        let (session, mark, free) = candidates.swap_remove(0);
        self.auto_free
            .tried
            .insert(session.id.clone(), Instant::now());
        let repository =
            match crate::repository_identity::load_record(&self.db.0, &session.project_id) {
                Ok(repository) => repository,
                Err(error) => {
                    diag!("automatic freeing of {}: {error:#}", session.id);
                    self.kept_as(
                        &session.id,
                        "unreadable",
                        "Noon couldn't read which repository it belongs to",
                    );
                    return Ok(());
                }
            };
        let begun = crate::workspace_cleanup_journal::interrupted(&self.db.0, &session.id)?;
        let merged_into = match begun.and_then(|begun| begun.target) {
            None => crate::workspace_cleanup_preview::merged_into(&self.db.0, &session.id)?,
            target => target,
        };
        self.auto_free.running = Some(session.id.clone());
        self.auto_free.called_off = Default::default();
        let data = self.dir.clone();
        let tx = self.tx.clone();
        let removed = mark.removed;
        std::thread::Builder::new()
            .name("atlas-auto-free".into())
            .spawn(move || {
                let looked = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    look(session.clone(), repository, &data, merged_into, mark, free)
                }))
                .unwrap_or_else(|_| Looked {
                    session,
                    seen: Seen {
                        at: auto_free::now(),
                        kept: Some("the look at it ended unexpectedly".into()),
                        code: Some("unreadable".into()),
                        removed,
                        ..Default::default()
                    },
                    free: None,
                    sweep: false,
                    taken: false,
                    error: Some("The look ended unexpectedly".into()),
                });
                let _ = tx.send(Message::AutoFree(Box::new(looked)));
            })?;
        Ok(())
    }

    /// A look's result: remembered for the totals, and the workspace freed if it may go.
    pub(super) fn auto_free_done(&mut self, looked: Looked) -> Result<()> {
        self.auto_free.running = None;
        let id = looked.session.id.clone();
        if let Some(error) = &looked.error {
            diag!("automatic freeing of {id}: {error}");
        }
        // Removed or freed meanwhile: nothing is noted of it anymore.
        if self.db.session(&id).is_err()
            || crate::workspace_cleanup_journal::fully_removed(&self.db.0, &id)?
        {
            self.auto_free.seen.remove(&id);
            return Ok(());
        }
        if looked.taken {
            diag!("removed task {id}: somebody went on with its branch, which stays");
            self.auto_free.seen.remove(&id);
            return self.discard_records(vec![id], None);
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
        let (bytes, head) = (looked.seen.bytes, looked.seen.head.clone());
        let mut seen = looked.seen;
        // How long the same refusal has kept it, as long as looks say that it may go.
        if looked.sweep || looked.free.is_some() {
            seen.refused = self.auto_free.seen.get(&id).and_then(|s| s.refused.clone());
        }
        self.remember_look(&id, seen);
        if looked.sweep {
            self.auto_free.progress = true;
            if let Err(error) = self.sweep(&id) {
                self.auto_free_refused(&id, Some(format!("{error:#}")));
            }
            return Ok(());
        }
        let Some(target) = looked.free else {
            return Ok(());
        };
        // Chosen or opened during the look: wanted again, it goes at a later one.
        if self.auto_free.called_off.load(Ordering::SeqCst) {
            return Ok(());
        }
        let called_off = self.auto_free.called_off.clone();
        #[cfg(debug_assertions)]
        let (held, data) = (id.clone(), self.dir.clone());
        let wanted = Arc::new(move || {
            #[cfg(debug_assertions)]
            hold_for_test("ATLAS_TEST_AUTO_FREE_HOLD_LAST", &held, &data);
            !called_off.load(Ordering::SeqCst)
        });
        let free = discard::Free {
            target,
            head,
            bytes,
            by_itself: true,
        };
        match self.free_by_itself(&id, free, wanted) {
            Ok(()) => self.auto_free.running = Some(id),
            // Something else uses it at this moment; looked at again soon.
            Err(error) => self.auto_free_refused(&id, Some(format!("{error:#}"))),
        }
        Ok(())
    }

    /// A freeing this started ended; `refused` says why it didn't happen.
    pub(super) fn auto_free_ended(&mut self, id: &str, refused: Option<String>) {
        self.auto_free.running = None;
        self.auto_free_refused(id, refused);
    }
    pub(super) fn auto_free_refused(&mut self, id: &str, refused: Option<String>) {
        let Some(why) = refused else {
            self.auto_free.seen.remove(id);
            self.auto_free.progress = true;
            return;
        };
        // Called off, it may still go when it's wanted again.
        let called_off = self.auto_free.called_off.load(Ordering::SeqCst);
        if let Some(mut seen) = self.auto_free.seen.get(id).cloned() {
            seen.can_free = called_off;
            seen.kept = (!called_off).then(|| why.trim_start_matches("Kept: ").to_owned());
            // Usually passing, and tried again: nothing for the user to decide, unless
            // it was the same for a day.
            let now = auto_free::now();
            let since = seen
                .refused
                .take()
                .filter(|(before, _)| *before == why)
                .map_or(now, |(_, since)| since);
            seen.refused = (!called_off).then(|| (why.clone(), since));
            let code = if now - since >= auto_free::DAY_MS {
                "stuck"
            } else {
                "busy"
            };
            seen.code = (!called_off).then(|| code.to_owned());
            if why.contains(crate::workspace_discard::IN_USE) {
                seen.code = Some("in_use".into());
                // The program may end at any time.
                let soon = millis("ATLAS_TEST_AUTO_FREE_IN_USE_MS", 5 * 60 * 1000).as_millis();
                seen.again = Some(auto_free::now() + soon as i64);
            }
            self.remember_look(id, seen);
        }
    }

    /// Listed under "Freed automatically".
    pub(super) fn auto_freed(&self, session: &Session, bytes: Option<u64>) -> Result<()> {
        let now = auto_free::now();
        let mut list: Vec<Freed> = self
            .freed_list()?
            .into_iter()
            .filter(|f| now - f.at < auto_free::FREED_DAYS * auto_free::DAY_MS)
            .collect();
        list.push(Freed {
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
            bytes,
            at: now,
        });
        set_metadata(&self.db, "auto_freed", &serde_json::to_string(&list)?)
    }
}

/// How long a look holds, unless something about the task changed.
fn relook() -> i64 {
    millis("ATLAS_TEST_AUTO_FREE_RELOOK_MS", 30 * 60 * 1000).as_millis() as i64
}

/// The worker: how the workspace stands, and with `free` whether it may go now.
fn look(
    session: Session,
    repository: crate::repository_identity::Repository,
    data: &Path,
    merged_into: Option<String>,
    mark: Mark,
    free: bool,
) -> Looked {
    let mut seen = Seen {
        at: auto_free::now(),
        merged_since: mark.seen_since,
        removed: mark.removed,
        ..Default::default()
    };
    let deadline = Instant::now() + Duration::from_secs(120);
    if mark.bare {
        // Its project's branches don't matter when nothing is lost.
        let loss =
            crate::workspace_loss::look(&session, Some(&repository), data, mark.made, deadline);
        let tip = loss.as_ref().ok().and_then(|loss| loss.tip.as_ref());
        if mark.left.is_some() && tip.is_some() && mark.left.as_ref() != tip {
            return Looked {
                session,
                seen,
                free: None,
                sweep: false,
                taken: true,
                error: None,
            };
        }
        if mark.away {
            if let Ok(loss) = &loss {
                seen.commits = loss.commits;
                seen.files = loss.changed.zip(loss.untracked).map(|(a, b)| a + b);
                seen.holds = loss.holds();
            }
            seen.kept = Some(
                "its folder is missing: it was deleted, or it is on another disk or computer"
                    .into(),
            );
            seen.code = Some("away".into());
            return Looked {
                session,
                seen,
                free: None,
                sweep: false,
                taken: false,
                error: None,
            };
        }
        if loss.is_ok_and(|loss| loss.nothing() && !loss.locked) {
            (seen.commits, seen.files) = (Some(0), Some(0));
            // A copy's branch and registration go; the task, when its copies have gone.
            let copy = session.copy_of.is_some() && !mark.sweep;
            return Looked {
                session,
                seen,
                free: copy.then_some(None),
                sweep: mark.sweep,
                taken: false,
                error: None,
            };
        }
    }
    if mark.made == Made::HalfDeleted {
        crate::workspace_loss::restore_ignore_files(&session, &repository, data);
    }
    let standing = crate::workspace_loss::standing(
        &session,
        &repository,
        data,
        merged_into.as_deref(),
        mark.made,
        deadline,
    );
    seen.bytes = crate::workspace_loss::size(&session, Duration::from_secs(120));
    let standing = match standing {
        Ok(standing) => standing,
        Err(error) => {
            seen.kept = Some(format!("{error:#}"));
            seen.code = Some("unreadable".into());
            return Looked {
                session,
                seen,
                free: None,
                sweep: false,
                taken: false,
                error: Some(format!("{error:#}")),
            };
        }
    };
    // What the user removed goes once it holds nothing, wherever its commits are.
    // So does what a failed creation left.
    let removed = (mark.removed || mark.made == Made::Unfinished)
        && standing.loss.nothing()
        && !standing.loss.locked;
    seen.commits = standing.loss.commits;
    seen.files = standing
        .loss
        .changed
        .zip(standing.loss.untracked)
        .map(|(changed, untracked)| changed + untracked);
    seen.holds = standing.loss.holds();
    if let Some(kept) = standing.kept.filter(|_| !removed) {
        seen.code = Some(kept.code.into());
        seen.kept = Some(kept.why);
    }
    if seen.kept.is_none() {
        seen.eligible = true;
        let head = standing.loss.head.clone();
        if head.is_none() || head != mark.seen_head {
            seen.merged_since = Some(auto_free::now());
        }
        // A task that committed nothing isn't merged work (a conversation, a task
        // stopped to come back to), unless Noon merged it: kept, for the user to free.
        if !mark.without_commits && head == session.base_commit {
            seen.kept =
                Some("its task made no commits; remove the task when you're done with it".into());
            seen.code = Some("no_commits".into());
        }
        seen.head = head;
    }
    seen.can_free = seen.kept.is_none();
    let free = (free && seen.can_free).then(|| (!removed).then_some(standing.target));
    #[cfg(debug_assertions)]
    if free.is_some() {
        hold_for_test("ATLAS_TEST_AUTO_FREE_HOLD", &session.id, data);
    }
    Looked {
        session,
        seen,
        free,
        sweep: false,
        taken: false,
        error: None,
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
