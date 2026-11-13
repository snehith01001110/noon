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

/// How the indexer ended a session's delta.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Finished {
    /// Applied.
    Done,
    /// Applied, but the worktree couldn't be listed: listed again at its pace.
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
    /// When it was last listed whole.
    listed: Option<Instant>,
    /// SK2a: when its relist in flight was ordered, and how long the last
    /// took from its order to its end.
    relist_sent: Option<Instant>,
    relist_cost: Duration,
    /// LM5a: whether it runs is to be told (it ended, or was found at startup).
    announce: bool,
}

#[derive(Default, Debug)]
pub struct LiveSet {
    sessions: BTreeMap<String, Live>,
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
        // A merge, rebase, checkout, reset or stash moved many paths.
        ("git_trace2", "git_operation") => {
            let finished = value.ends_with(":finished");
            let moves = [
                "merge",
                "rebase",
                "checkout",
                "switch",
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

    /// The deltas due at `now`, oldest first; each session's is then in flight.
    pub fn due(&mut self, now: Instant) -> Vec<Delta> {
        // Listings at a task's pace: while its sampler or watcher can't see
        // (again each pace), and once for a commit or a failed listing.
        for live in self.sessions.values_mut() {
            let unseen = live.running && (live.blind || live.watch_blind);
            let pace = BLIND.max(live.relist_cost * BLIND_COST_TIMES).min(MAX_PACE);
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
        let mut ready: Vec<(&String, &mut Live)> = self
            .sessions
            .iter_mut()
            .filter(|(_, l)| {
                !l.in_flight
                    && (l.relist || !l.dirty.is_empty() || l.announce)
                    && l.not_before.is_none_or(|t| now >= t)
                    && match (l.first, l.last) {
                        (Some(first), Some(last)) => now >= last + QUIET || now >= first + LATENCY,
                        _ => false,
                    }
            })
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
        if let Some(sent) = live.relist_sent.take() {
            live.relist_cost = now.saturating_duration_since(sent);
        }
        if finished == Finished::Unlisted {
            live.wanted = true;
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
mod tests {
    use super::*;

    fn id(path: &str) -> String {
        base64::Engine::encode(&base64::engine::general_purpose::STANDARD, path)
    }

    fn started(now: Instant) -> LiveSet {
        let mut live = LiveSet::default();
        live.start("s", "p", PathBuf::from("/w/s"), now, 1);
        live
    }

    #[test]
    fn a_started_task_is_listed_once_it_settles() {
        let t = Instant::now();
        let mut live = started(t);
        assert!(
            live.due(t + Duration::from_millis(1_500)).is_empty(),
            "not before it settles"
        );
        let [delta] = <[Delta; 1]>::try_from(live.due(t + SETTLE)).unwrap();
        assert!(
            delta.relist
                && delta.paths.is_empty()
                && delta.worktree == std::path::Path::new("/w/s")
        );
        assert!(
            live.due(t + Duration::from_secs(10)).is_empty(),
            "nothing more"
        );
    }

    #[test]
    fn edits_wait_for_a_quiet_second_or_three_seconds_and_one_is_in_flight() {
        let t = Instant::now();
        let mut live = started(t);
        live.due(t + SETTLE);
        live.done("s", Finished::Done, t + SETTLE, 2);
        let t = t + Duration::from_secs(5);
        live.observe(
            "s",
            "workspace_watch",
            "edit",
            "write",
            Some(&id("a.ts")),
            t,
            10,
        );
        assert!(
            live.due(t + Duration::from_millis(900)).is_empty(),
            "a second of quiet first"
        );
        // A steady stream: due 3 s after the first change, whatever follows.
        for k in 1..=5 {
            live.observe(
                "s",
                "workspace_watch",
                "edit",
                "write",
                Some(&id(&format!("f{k}.ts"))),
                t + Duration::from_millis(500 * k),
                10,
            );
        }
        assert!(live.due(t + Duration::from_millis(2_900)).is_empty());
        let [delta] = <[Delta; 1]>::try_from(live.due(t + LATENCY)).unwrap();
        assert_eq!(delta.paths.len(), 6);
        assert!(!delta.relist && delta.observed_at == 10);
        // In flight: a newer change waits for it.
        live.observe(
            "s",
            "git_status",
            "file_state",
            "D.",
            Some(&id("gone.ts")),
            t + Duration::from_secs(4),
            20,
        );
        assert!(
            live.due(t + Duration::from_secs(9)).is_empty(),
            "one in flight"
        );
        live.done("s", Finished::Done, t + Duration::from_secs(9), 30);
        let [next] = <[Delta; 1]>::try_from(live.due(t + Duration::from_secs(9))).unwrap();
        assert_eq!(next.paths, [b"gone.ts".to_vec()]);
    }

    #[test]
    fn gaps_operations_and_lost_deltas_list_the_worktree_again() {
        let t = Instant::now();
        let mut live = started(t);
        live.due(t + SETTLE);
        live.done("s", Finished::Done, t + SETTLE, 2);
        let t = t + Duration::from_secs(5);
        live.observe(
            "s",
            "workspace_watch",
            "observer_gap",
            "tracking_limit",
            None,
            t,
            1,
        );
        assert!(live.due(t + QUIET)[0].relist);
        live.done("s", Finished::Done, t + QUIET, 1);
        let t = t + Duration::from_secs(5);
        live.observe(
            "s",
            "git_trace2",
            "git_operation",
            "checkout:started",
            None,
            t,
            1,
        );
        assert!(
            live.due(t + Duration::from_secs(5)).is_empty(),
            "a started operation is nothing yet"
        );
        // SK2a review: a commit lists at the task's pace (below), not at once.
        live.observe(
            "s",
            "git_trace2",
            "git_operation",
            "commit:finished",
            None,
            t,
            1,
        );
        assert!(live.due(t + QUIET).is_empty(), "a commit waits its pace");
        live.observe(
            "s",
            "git_trace2",
            "git_operation",
            "checkout:finished",
            None,
            t,
            1,
        );
        assert!(live.due(t + QUIET)[0].relist);
        // The child ended with it: listed again.
        live.done("s", Finished::Lost, t + QUIET, 1);
        assert!(live.due(t + QUIET + QUIET)[0].relist);
    }

    fn commit(live: &mut LiveSet, now: Instant) {
        live.observe(
            "s",
            "git_trace2",
            "git_operation",
            "commit:finished",
            None,
            now,
            1,
        );
    }

    #[test]
    fn a_commit_lists_the_task_once_at_its_pace() {
        // SK2a review: what differs from the base is the same, but a commit is
        // when an overlay was set right (a file created and deleted between two
        // samples): it is listed once its pace has passed since the last.
        let t = Instant::now();
        let mut live = started(t);
        live.due(t + SETTLE);
        live.done("s", Finished::Done, t + SETTLE, 2);
        commit(&mut live, t + SETTLE);
        commit(&mut live, t + SETTLE + QUIET);
        assert!(
            live.due(t + SETTLE + Duration::from_secs(9)).is_empty(),
            "not within ten seconds of the last listing"
        );
        let [delta] = <[Delta; 1]>::try_from(live.due(t + SETTLE + BLIND)).unwrap();
        assert!(delta.relist && delta.observed_at > 0);
        live.done("s", Finished::Done, t + SETTLE + BLIND, 3);
        assert!(
            live.due(t + Duration::from_secs(60)).is_empty(),
            "two commits, one listing"
        );
        // A commit long after the last listing lists at once (after its quiet).
        let later = t + Duration::from_secs(100);
        commit(&mut live, later);
        assert!(live.due(later)[0].relist);
    }

    #[test]
    fn a_listing_that_failed_is_tried_again_at_its_pace() {
        // SK2a review: the overlay stays `tracking_limited` (its forecast
        // unavailable) until a listing works.
        let t = Instant::now();
        let mut live = started(t);
        live.due(t + SETTLE);
        live.done(
            "s",
            Finished::Unlisted,
            t + SETTLE + Duration::from_secs(5),
            2,
        );
        let t = t + SETTLE;
        assert!(
            live.due(t + Duration::from_secs(19)).is_empty(),
            "4 × its 5 s cost from its order"
        );
        assert!(live.due(t + Duration::from_secs(21))[0].relist);
        live.done("s", Finished::Done, t + Duration::from_secs(22), 3);
        assert!(
            live.due(t + Duration::from_secs(200)).is_empty(),
            "listed: no more"
        );
    }

    #[test]
    fn a_watcher_that_lost_events_lists_the_task() {
        // SK2a review: edits lost in a watcher's rescan, or while it is
        // unavailable, go unseen by the sampler when the file was already
        // changed: listed at once, then at its pace until it sees again.
        let t = Instant::now();
        let mut live = started(t);
        live.due(t + SETTLE);
        live.done("s", Finished::Done, t + SETTLE, 2);
        let t = t + SETTLE + Duration::from_secs(30);
        let watch = |live: &mut LiveSet, value: &str, now: Instant| {
            live.observe(
                "s",
                "workspace_watch",
                "observer_state",
                value,
                None,
                now,
                1,
            )
        };
        watch(&mut live, "unavailable", t);
        assert!(live.due(t + QUIET)[0].relist, "at once");
        live.done("s", Finished::Done, t + QUIET, 1);
        assert!(live.due(t + Duration::from_secs(5)).is_empty());
        assert!(live.due(t + QUIET + BLIND)[0].relist, "again at its pace");
        live.done("s", Finished::Done, t + QUIET + BLIND, 1);
        watch(&mut live, "available", t + Duration::from_secs(12));
        assert!(
            live.due(t + Duration::from_secs(100)).is_empty(),
            "seeing again: no more"
        );
    }

    #[test]
    fn a_tasks_pace_is_at_most_a_minute() {
        // SK2a review: one very slow listing (a base build's setup ahead of
        // it) doesn't leave a blind task unlisted for minutes.
        let t = Instant::now();
        let mut live = started(t);
        live.due(t + SETTLE);
        live.observe(
            "s",
            "git_status",
            "observer_state",
            "unavailable",
            None,
            t + SETTLE,
            2,
        );
        live.done("s", Finished::Done, t + SETTLE + Duration::from_secs(40), 2);
        let t = t + SETTLE;
        assert!(live.due(t + Duration::from_secs(59)).is_empty());
        assert!(
            live.due(t + Duration::from_secs(61))[0].relist,
            "60 s, not 4 × 40 s"
        );
    }

    #[test]
    fn a_blind_tasks_relists_back_off_with_their_cost() {
        // SK2a: a relist that took 10 s from its order to its end (a large
        // worktree, an indexer behind) waits 4 × 10 s before the next.
        let t = Instant::now();
        let mut live = started(t);
        live.due(t + SETTLE);
        live.done("s", Finished::Done, t + SETTLE, 2);
        live.observe(
            "s",
            "git_status",
            "observer_state",
            "unavailable",
            None,
            t + SETTLE,
            2,
        );
        let t = t + SETTLE + BLIND;
        let [first] = <[Delta; 1]>::try_from(live.due(t)).unwrap();
        assert!(first.relist);
        live.done("s", Finished::Done, t + Duration::from_secs(10), 3);
        assert!(
            live.due(t + Duration::from_secs(20)).is_empty(),
            "not after 10 s"
        );
        assert!(
            live.due(t + Duration::from_secs(39)).is_empty(),
            "nor before 4 × 10 s from its order"
        );
        assert!(live.due(t + Duration::from_secs(41))[0].relist);
    }

    #[test]
    fn large_bursts_go_in_slices_and_sessions_take_turns() {
        let t = Instant::now();
        let mut live = started(t);
        live.start("r", "p", PathBuf::from("/w/r"), t, 1);
        for s in ["s", "r"] {
            live.due(t + SETTLE);
            live.done(s, Finished::Done, t + SETTLE, 2);
        }
        let t = t + Duration::from_secs(5);
        for k in 0..100 {
            live.observe(
                "s",
                "workspace_watch",
                "edit",
                "write",
                Some(&id(&format!("f{k:03}"))),
                t,
                1,
            );
        }
        live.observe(
            "r",
            "workspace_watch",
            "edit",
            "write",
            Some(&id("x")),
            t + Duration::from_millis(10),
            1,
        );
        let deltas = live.due(t + QUIET + Duration::from_millis(10));
        assert_eq!(
            deltas
                .iter()
                .map(|d| (d.session.as_str(), d.paths.len()))
                .collect::<Vec<_>>(),
            [("s", MAX_PATHS), ("r", 1)]
        );
        live.done("s", Finished::Done, t + Duration::from_secs(2), 1);
        let rest = live.due(t + Duration::from_secs(2));
        assert_eq!(rest.len(), 1);
        assert_eq!(rest[0].paths.len(), 100 - MAX_PATHS);
    }

    #[test]
    fn ended_tasks_hear_only_the_user_and_base_changes_and_deleted_ones_nothing() {
        let t = Instant::now();
        let mut live = started(t);
        live.due(t + SETTLE);
        live.done("s", Finished::Done, t + SETTLE, 2);
        live.stop("s");
        // LM5a: its overlay is told, once, that it no longer runs.
        let told = live.due(t + Duration::from_secs(4));
        assert!(told.len() == 1 && !told[0].live && told[0].paths.is_empty() && !told[0].relist);
        live.done("s", Finished::Done, t + Duration::from_secs(4), 1);
        let t = t + Duration::from_secs(5);
        live.observe(
            "s",
            "workspace_watch",
            "edit",
            "write",
            Some(&id("a")),
            t,
            1,
        );
        assert!(
            live.due(t + Duration::from_secs(5)).is_empty(),
            "an ended task's watcher doesn't reach it"
        );
        live.written("s", &id("saved.md"), t, 1);
        assert_eq!(live.due(t + QUIET)[0].paths, [b"saved.md".to_vec()]);
        live.done("s", Finished::Done, t + QUIET, 1);
        live.base_changed("p", t + Duration::from_secs(2), 1);
        live.base_changed("other", t + Duration::from_secs(2), 1);
        assert!(live.due(t + Duration::from_secs(3))[0].relist);
        assert_eq!(live.drop_session("s"), Some("p".into()));
        live.observe(
            "s",
            "workspace_watch",
            "edit",
            "write",
            Some(&id("a")),
            t,
            1,
        );
        assert!(live.due(t + Duration::from_secs(60)).is_empty());
    }

    #[test]
    fn reads_observer_states_and_empty_paths_are_nothing() {
        let t = Instant::now();
        let mut live = started(t);
        live.due(t + SETTLE);
        live.done("s", Finished::Done, t + SETTLE, 2);
        live.observe(
            "s",
            "claude_hooks",
            "read",
            "Read",
            Some(&id("b")),
            t + SETTLE,
            1,
        );
        live.observe(
            "s",
            "git_status",
            "observer_state",
            "available",
            None,
            t + SETTLE,
            1,
        );
        live.observe(
            "s",
            "workspace_watch",
            "edit",
            "write",
            Some(""),
            t + SETTLE,
            1,
        );
        assert!(live.due(t + Duration::from_secs(60)).is_empty());
        live.observe(
            "s",
            "workspace_watch",
            "edit",
            "write",
            Some(&id("a")),
            t + SETTLE,
            1,
        );
        let [delta] = <[Delta; 1]>::try_from(live.due(t + SETTLE + QUIET)).unwrap();
        assert_eq!(delta.paths, [b"a".to_vec()]);
    }

    #[test]
    fn retained_ended_tasks_hear_saves_git_panel_writes_and_bases() {
        let t = Instant::now();
        let mut live = LiveSet::default();
        live.retain("old", "p", PathBuf::from("/w/old"));
        // LM5a: told it doesn't run, once.
        let told = live.due(t + QUIET + QUIET);
        assert!(told.len() == 1 && !told[0].live && told[0].paths.is_empty());
        live.done("old", Finished::Done, t + QUIET + QUIET, 1);
        assert!(
            live.due(t + Duration::from_secs(60)).is_empty(),
            "nothing until something changes"
        );
        live.observe(
            "old",
            "workspace_watch",
            "edit",
            "write",
            Some(&id("a")),
            t,
            1,
        );
        assert!(
            live.due(t + Duration::from_secs(5)).is_empty(),
            "no watcher reaches an ended task"
        );
        live.written("old", &id("saved.md"), t, 1);
        assert_eq!(live.due(t + QUIET)[0].paths, [b"saved.md".to_vec()]);
        live.done("old", Finished::Done, t + QUIET, 1);
        live.relist("old", t + Duration::from_secs(2), 1);
        assert!(
            live.due(t + Duration::from_secs(3))[0].relist,
            "a Git panel write lists it again"
        );
        live.done("old", Finished::Done, t + Duration::from_secs(3), 1);
        live.base_changed("p", t + Duration::from_secs(4), 1);
        assert!(live.due(t + Duration::from_secs(5))[0].relist);
        // A later start takes it over.
        live.done("old", Finished::Done, t + Duration::from_secs(5), 1);
        live.start(
            "old",
            "p",
            PathBuf::from("/w/old"),
            t + Duration::from_secs(6),
            1,
        );
        assert!(live.due(t + Duration::from_secs(6) + SETTLE)[0].relist);
    }

    #[test]
    fn a_task_whose_git_status_is_blind_is_listed_every_ten_seconds() {
        let start = Instant::now();
        let mut live = started(start);
        live.due(start + SETTLE);
        live.done("s", Finished::Done, start + SETTLE, 2);
        // Listed at SETTLE; blind from 5 s: listed again ten seconds after that listing.
        live.observe(
            "s",
            "git_status",
            "observer_state",
            "unavailable",
            None,
            start + Duration::from_secs(5),
            1,
        );
        assert!(
            live.due(start + SETTLE + Duration::from_secs(9)).is_empty(),
            "not before ten seconds"
        );
        let t = start + SETTLE + BLIND;
        let first = live.due(t);
        assert!(first.len() == 1 && first[0].relist, "blind: listed");
        live.done("s", Finished::Done, t, 1);
        assert!(
            live.due(t + Duration::from_secs(5)).is_empty(),
            "not before ten seconds"
        );
        assert!(live.due(t + BLIND)[0].relist, "every ten seconds");
        live.done("s", Finished::Done, t + BLIND, 1);
        // Seeing again: no more.
        live.observe(
            "s",
            "git_status",
            "observer_state",
            "available",
            None,
            t + BLIND,
            1,
        );
        assert!(live.due(t + Duration::from_secs(80)).is_empty());
        // Past its path limit (one gap, then nothing) counts as blind too: the gap
        // lists it, then every ten seconds; a file state means it sees again.
        live.observe(
            "s",
            "git_status",
            "observer_gap",
            "tracking_limit",
            None,
            t + Duration::from_secs(80),
            1,
        );
        assert!(live.due(t + Duration::from_secs(81))[0].relist);
        live.done("s", Finished::Done, t + Duration::from_secs(81), 1);
        assert!(live.due(t + Duration::from_secs(91))[0].relist);
        live.done("s", Finished::Done, t + Duration::from_secs(91), 1);
        live.observe(
            "s",
            "git_status",
            "file_state",
            "M.",
            Some(&id("x")),
            t + Duration::from_secs(92),
            1,
        );
        live.due(t + Duration::from_secs(94));
        live.done("s", Finished::Done, t + Duration::from_secs(94), 1);
        assert!(live.due(t + Duration::from_secs(120)).is_empty());
        // An ended blind task isn't listed.
        live.observe(
            "s",
            "git_status",
            "observer_state",
            "unavailable",
            None,
            t + Duration::from_secs(120),
            1,
        );
        live.stop("s");
        let told = live.due(t + Duration::from_secs(200));
        assert!(
            told.len() == 1 && !told[0].relist && !told[0].live,
            "told it ended, not listed"
        );
        live.done("s", Finished::Done, t + Duration::from_secs(200), 1);
        assert!(live.due(t + Duration::from_secs(300)).is_empty());
    }

    /// XP4: an `outside` edit names a file of another project: never the
    /// task's own overlay.
    #[test]
    fn an_outside_edit_never_reaches_the_tasks_overlay() {
        let now = Instant::now();
        let mut live = started(now);
        live.observe(
            "s",
            "claude_hooks",
            "outside",
            "edit",
            Some(&id("src/a.rs")),
            now,
            1,
        );
        live.observe(
            "s",
            "codex_hooks",
            "outside",
            "edit",
            Some(&id("src/a.rs")),
            now,
            1,
        );
        assert!(live.sessions["s"].dirty.is_empty());
        live.observe(
            "s",
            "claude_hooks",
            "edit",
            "Edit",
            Some(&id("src/a.rs")),
            now,
            1,
        );
        assert_eq!(live.sessions["s"].dirty.len(), 1);
    }
}
