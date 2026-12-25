//! LM4: what each task's worktree changed since the code graph last looked,
//! and when to tell the indexer (`delta`). Fed from what the runtime already
//! observes, never by reading the worktree:
//! - the workspace watcher's edits, and the Git status sampler's file states
//!   (a changed, added or deleted path, or one that left the status);
//! - Claude's edits with a file, and the user's own saves in a task;
//! - a gap in either observer, the workspace watcher losing events, and a Git
//!   operation that rewrites files (merge, rebase, checkout, reset, stash)
//!   finishing: these ask the indexer to list the worktree's changes itself
//!   (`relist`), the paths seen being incomplete.
//! - A commit, a listing that failed, and a task whose Git status sampler or
//!   watcher can't see ask for a listing at the task's pace (SK2a): 10 s, or 4
//!   times what its last listing cost, at most a minute, after the last one. A
//!   commit changes nothing that differs from the base, but it is when an
//!   overlay was set right (a file created and deleted between two samples,
//!   an edit an observer missed).
//!
//! A session's delta is due 1 s after its last change, or 3 s after its first
//! under a steady stream; one is in flight per session at a time, the oldest
//! first across sessions, with at most `MAX_PATHS` paths (the rest wait for
//! the next). A task that starts is listed once after 2 s. A task that ends
//! keeps its place: its footprint still matters, but nothing it does reaches
//! it any more until a base change lists it again.

use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;
use std::time::{Duration, Instant};

/// A delta is due this long after a session's last change...
pub const QUIET: Duration = Duration::from_secs(1);
/// ...or this long after its first, whatever follows.
pub const LATENCY: Duration = Duration::from_secs(3);
/// A started task is listed once, this long after it starts.
pub const SETTLE: Duration = Duration::from_secs(2);
/// Paths one delta carries at most.
pub const MAX_PATHS: usize = 64;
/// LM4 review: while a running task's Git status sampler can't see (it is
/// unavailable, or past its path limit), deletes go unseen: its worktree is
/// listed again this often.
pub const BLIND: Duration = Duration::from_secs(10);
/// SK2a: ...or, when its listings are slow (a large worktree, a busy Mac, an
/// indexer behind), this many times as long as the last took from its order
/// to its end, so blind tasks can't keep the indexer listing.
pub const BLIND_COST_TIMES: u32 = 4;
/// SK2a review: a listing at a task's pace waits at most this long.
pub const MAX_PACE: Duration = Duration::from_secs(60);

/// A listing that failed twice in a row waits twice as long each time, at most this: a cause that
/// stays (Git timing out for ten seconds each time) doesn't hold the other tasks up.
pub const MAX_RETRY: Duration = Duration::from_secs(300);

/// How the indexer ended a session's delta.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Finished {
    /// Applied.
    Done,
    /// Applied, but the worktree couldn't be listed, or Git didn't say which of its new
    /// files are ignored: listed again at its pace.
    Unlisted,
    /// Lost (the child ended, or never started): listed again.
    Lost,
}

/// One order for the indexer: these paths of a task's worktree (or all its
/// changes, `relist`) changed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Delta {
    pub project: String,
    pub session: String,
    pub worktree: PathBuf,
    /// Repository-relative paths, sorted.
    pub paths: Vec<Vec<u8>>,
    pub relist: bool,
    /// LM5a: the task runs (an ended task's overlay is kept, not live).
    pub live: bool,
    /// When the oldest change it carries was observed (ms since the epoch).
    pub observed_at: i64,
}

#[derive(Debug)]
struct Live {
    project: String,
    worktree: PathBuf,
    dirty: BTreeSet<Vec<u8>>,
    relist: bool,
    /// The first and last change since the last delta.
    first: Option<Instant>,
    last: Option<Instant>,
    first_at: i64,
    /// Not before this (a started task settles first).
    not_before: Option<Instant>,
    in_flight: bool,
    /// The task runs; an ended one is only listed again on a base change.
    running: bool,
    /// Its Git status sampler can't see (deletes would go unseen).
    blind: bool,
    /// SK2a review: its workspace watcher is unavailable (edits to a file
    /// already changed would go unseen).
    watch_blind: bool,
    /// SK2a review: a listing is wanted at its pace (a commit, a listing that
    /// failed).
    wanted: bool,
    /// How many listings in a row ended `Unlisted`.
    failures: u32,
    /// When it was last listed whole.
    listed: Option<Instant>,
    /// SK2a: when its relist in flight was ordered, and how long the last
    /// took from its order to its end.
    relist_sent: Option<Instant>,
    relist_cost: Duration,
    /// LM5a: whether it runs is to be told (it ended, or was found at startup).
    announce: bool,
}

/// OG6: whether a task's folder is gone: nothing at its path. Any other error
/// (permissions, a stale network mount, a file in its place) isn't: its delta
/// fails as before and is logged once while the reason holds.
pub fn folder_gone(path: &std::path::Path) -> bool {
    matches!(std::fs::metadata(path), Err(e) if e.kind() == std::io::ErrorKind::NotFound)
}

#[derive(Default, Debug)]
pub struct LiveSet {
    sessions: BTreeMap<String, Live>,
    /// OG6: (project, task) no longer followed because its folder is gone.
    gone: Vec<(String, String)>,
    /// Whether a task's folder exists: `Path::is_dir` unless a test says.
    folders: Option<fn(&std::path::Path) -> bool>,
}

/// What an observation means for a worktree.
enum Meaning {
    Path(Vec<u8>),
    Relist,
    /// A listing at the task's pace (SK2a review).
    Paced,
    Nothing,
}

fn meaning(source: &str, kind: &str, value: &str, file_id: Option<&str>) -> Meaning {
    let path = || {
        file_id
            .and_then(|id| {
                base64::Engine::decode(&base64::engine::general_purpose::STANDARD, id).ok()
            })
            .filter(|path| !path.is_empty())
    };
    match (source, kind) {
        // An edit (the watcher, or an agent's hook), or a path's Git status.
        (_, "edit") | ("git_status", "file_state") => {
            path().map_or(Meaning::Nothing, Meaning::Path)
        }
        // Paths may have gone unseen.
        (_, "observer_gap") => Meaning::Relist,
        // SK2a review: the watcher lost events (a rescan), or stopped.
        ("workspace_watch", "observer_state") if value == "unavailable" => Meaning::Relist,
        // SK2a review: a commit rewrites no file, but an overlay is set right
        // by the listing it used to make.
        ("git_trace2", "git_operation") if value == "commit:finished" => Meaning::Paced,
        // A merge, rebase, checkout, reset or stash moved many paths; one that
        // failed may have too (OG3 review: a rebase stopped at a conflict has
        // rewritten files, and the watcher no longer reports what Git writes).
        ("git_trace2", "git_operation") => {
            let finished = value.ends_with(":finished") || value.ends_with(":failed");
            let moves = [
                "merge",
                "rebase",
                "checkout",
                "switch",
                "restore",
                "reset",
                "stash",
                "pull",
                "cherry-pick",
                "revert",
                "am",
            ]
            .iter()
            .any(|command| value.starts_with(&format!("{command}:")));
            if finished && moves {
                Meaning::Relist
            } else {
                Meaning::Nothing
            }
        }
        _ => Meaning::Nothing,
    }
}

impl LiveSet {
    /// A task started (or resumed) in `worktree`: listed once it settles.
    pub fn start(
        &mut self,
        session: &str,
        project: &str,
        worktree: PathBuf,
        now: Instant,
        at: i64,
    ) {
        let live = self
            .sessions
            .entry(session.to_owned())
            .or_insert_with(|| Live {
                project: project.to_owned(),
                worktree: worktree.clone(),
                dirty: BTreeSet::new(),
                relist: false,
                first: None,
                last: None,
                first_at: at,
                not_before: None,
                in_flight: false,
                running: true,
                blind: false,
                watch_blind: false,
                wanted: false,
                failures: 0,
                listed: None,
                relist_sent: None,
                relist_cost: Duration::ZERO,
                announce: false,
            });
        live.project = project.to_owned();
        live.worktree = worktree;
        live.running = true;
        live.relist = true;
        live.first.get_or_insert(now);
        live.last = Some(now);
        live.first_at = at;
        live.not_before = Some(now + SETTLE);
    }

    /// LM4 review: a task this runtime didn't start but whose workspace remains
    /// (after a restart): followed as ended, for the user's saves, its Git panel
    /// writes and base changes.
    pub fn retain(&mut self, session: &str, project: &str, worktree: PathBuf) {
        let now = Instant::now();
        self.sessions
            .entry(session.to_owned())
            .or_insert_with(|| Live {
                project: project.to_owned(),
                worktree,
                dirty: BTreeSet::new(),
                relist: false,
                // LM5a: its overlay, if it has one, is told it doesn't run.
                first: Some(now),
                last: Some(now),
                first_at: crate::protocol::now(),
                not_before: None,
                in_flight: false,
                running: false,
                blind: false,
                watch_blind: false,
                wanted: false,
                failures: 0,
                listed: None,
                relist_sent: None,
                relist_cost: Duration::ZERO,
                announce: true,
            });
    }

    /// LM4 review: something changed the worktree that no observer reports (a
    /// Git panel write): it is listed again.
    pub fn relist(&mut self, session: &str, now: Instant, at: i64) {
        let Some(live) = self.sessions.get_mut(session) else {
            return;
        };
        live.relist = true;
        if live.first.is_none() {
            live.first = Some(now);
            live.first_at = at;
        }
        live.last = Some(now);
    }

    /// The task ended: kept, listed again only on a base change.
    pub fn stop(&mut self, session: &str) {
        if let Some(live) = self.sessions.get_mut(session) {
            live.running = false;
            // LM5a: its overlay is told it no longer runs.
            live.announce = true;
            let now = Instant::now();
            if live.first.is_none() {
                live.first = Some(now);
                live.first_at = crate::protocol::now();
            }
            live.last = Some(now);
        }
    }

    /// The task is gone (deleted, or its workspace cleaned up): forgotten.
    /// Its project, so the indexer drops its overlay too.
    pub fn drop_session(&mut self, session: &str) -> Option<String> {
        self.sessions.remove(session).map(|live| live.project)
    }

    /// An observation of a running task's worktree.
    #[allow(clippy::too_many_arguments)]
    pub fn observe(
        &mut self,
        session: &str,
        source: &str,
        kind: &str,
        value: &str,
        file_id: Option<&str>,
        now: Instant,
        at: i64,
    ) {
        let Some(live) = self.sessions.get_mut(session).filter(|l| l.running) else {
            return;
        };
        // Whether the Git status sampler sees: unavailable or past its path
        // limit it reports nothing more, deletes included (LM4 review).
        match (source, kind, value) {
            ("git_status", "observer_state", "unavailable") | ("git_status", "observer_gap", _) => {
                live.blind = true
            }
            ("git_status", "observer_state", "available") | ("git_status", "file_state", _) => {
                live.blind = false
            }
            ("workspace_watch", "observer_state", "unavailable") => live.watch_blind = true,
            ("workspace_watch", "observer_state", "available") => live.watch_blind = false,
            _ => {}
        }
        match meaning(source, kind, value, file_id) {
            Meaning::Path(path) => {
                live.dirty.insert(path);
            }
            Meaning::Relist => live.relist = true,
            Meaning::Paced => {
                live.wanted = true;
                live.failures = 0;
                return;
            }
            Meaning::Nothing => return,
        }
        if live.first.is_none() {
            live.first = Some(now);
            live.first_at = at;
        }
        live.last = Some(now);
    }

    /// The user saved `file_id` (base64 of its path) in a task's worktree, which
    /// the watcher keeps to itself: counted whether the task runs or not.
    pub fn written(&mut self, session: &str, file_id: &str, now: Instant, at: i64) {
        let Some(live) = self.sessions.get_mut(session) else {
            return;
        };
        let Some(path) =
            base64::Engine::decode(&base64::engine::general_purpose::STANDARD, file_id)
                .ok()
                .filter(|p| !p.is_empty())
        else {
            return;
        };
        live.dirty.insert(path);
        if live.first.is_none() {
            live.first = Some(now);
            live.first_at = at;
        }
        live.last = Some(now);
    }

    /// The project's code graph base changed (a new map after a commit, merge
    /// or checkout): every task of it is listed again, ended ones included.
    pub fn base_changed(&mut self, project: &str, now: Instant, at: i64) {
        for live in self.sessions.values_mut().filter(|l| l.project == project) {
            live.relist = true;
            if live.first.is_none() {
                live.first = Some(now);
                live.first_at = at;
            }
            live.last = Some(now);
        }
    }

    /// Whether a task's delta is due now.
    fn ready(l: &Live, now: Instant) -> bool {
        !l.in_flight
            && (l.relist || !l.dirty.is_empty() || l.announce)
            && l.not_before.is_none_or(|t| now >= t)
            && match (l.first, l.last) {
                (Some(first), Some(last)) => now >= last + QUIET || now >= first + LATENCY,
                _ => false,
            }
    }

    /// OG6: the tasks `due` stopped following because their folder is gone, once.
    pub fn take_gone(&mut self) -> Vec<(String, String)> {
        std::mem::take(&mut self.gone)
    }

    /// The deltas due at `now`, oldest first; each session's is then in flight.
    pub fn due(&mut self, now: Instant) -> Vec<Delta> {
        // Listings at a task's pace: while its sampler or watcher can't see
        // (again each pace), and once for a commit or a failed listing.
        for live in self.sessions.values_mut() {
            let unseen = live.running && (live.blind || live.watch_blind);
            let pace = BLIND.max(live.relist_cost * BLIND_COST_TIMES).min(MAX_PACE);
            let pace = match live.failures {
                0..=2 => pace,
                again => (pace * (1 << (again - 2).min(5))).min(MAX_RETRY),
            };
            if (unseen || live.wanted)
                && !live.in_flight
                && !live.relist
                && live.listed.is_none_or(|t| now >= t + pace)
            {
                live.relist = true;
                if live.first.is_none() {
                    live.first = Some(now.checked_sub(LATENCY).unwrap_or(now));
                    live.first_at = crate::protocol::now();
                }
                live.last
                    .get_or_insert(now.checked_sub(QUIET).unwrap_or(now));
            }
        }
        // OG6: a task whose folder is gone (deleted by hand, not by Noon's cleanup)
        // stops being followed instead of failing at the folder's open at every
        // base, for good. A start or a resume follows it again, as does the next
        // start of the runtime if the folder is back.
        let gone: Vec<String> = self
            .sessions
            .iter()
            .filter(|(_, l)| {
                Self::ready(l, now)
                    && !self
                        .folders
                        .map_or_else(|| !folder_gone(&l.worktree), |f| f(&l.worktree))
            })
            .map(|(id, _)| id.clone())
            .collect();
        for id in gone {
            if let Some(live) = self.sessions.remove(&id) {
                self.gone.push((live.project, id));
            }
        }
        let mut ready: Vec<(&String, &mut Live)> = self
            .sessions
            .iter_mut()
            .filter(|(_, l)| Self::ready(l, now))
            .collect();
        ready.sort_by_key(|(id, l)| (l.first, (*id).clone()));
        ready
            .into_iter()
            .map(|(id, live)| {
                let paths: Vec<Vec<u8>> = live.dirty.iter().take(MAX_PATHS).cloned().collect();
                for path in &paths {
                    live.dirty.remove(path);
                }
                let delta = Delta {
                    project: live.project.clone(),
                    session: id.clone(),
                    worktree: live.worktree.clone(),
                    paths,
                    relist: live.relist,
                    live: live.running,
                    observed_at: live.first_at,
                };
                if live.relist {
                    live.listed = Some(now);
                    live.relist_sent = Some(now);
                    live.wanted = false;
                }
                live.announce = false;
                live.relist = false;
                live.in_flight = true;
                live.not_before = None;
                // What is left waits for the next delta, due at once once this one is done.
                if live.dirty.is_empty() {
                    live.first = None;
                    live.last = None;
                }
                delta
            })
            .collect()
    }

    /// The indexer finished a session's delta; one that was lost (the child
    /// ended) lists the worktree again next time, its paths being gone, and
    /// one whose listing failed lists it again at its pace.
    pub fn done(&mut self, session: &str, finished: Finished, now: Instant, at: i64) {
        let Some(live) = self.sessions.get_mut(session) else {
            return;
        };
        live.in_flight = false;
        let sent = live.relist_sent.take();
        if let Some(sent) = sent {
            live.relist_cost = now.saturating_duration_since(sent);
        }
        // Only a listing moves the count: a delta of named paths that asked Git nothing
        // says nothing of it, and several that failed at once are one failure.
        match finished {
            Finished::Unlisted => {
                live.wanted = true;
                live.failures = live.failures.saturating_add(u32::from(sent.is_some()));
            }
            Finished::Done if sent.is_some() => live.failures = 0,
            Finished::Done | Finished::Lost => {}
        }
        if finished == Finished::Lost {
            live.relist = true;
            if live.first.is_none() {
                live.first = Some(now);
                live.first_at = at;
            }
            live.last.get_or_insert(now);
        }
    }
}

#[cfg(test)]
mod tests;
