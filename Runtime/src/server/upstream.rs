//! When `crate::upstream_fetch` runs: one project at a time, for projects with a task
//! not archived; a few seconds after an agent's turn ends (it may just have merged its
//! pull request), and every five minutes otherwise. A failure waits twice as long each
//! time, up to an hour (a turn's end tries again a minute after it at the earliest),
//! and is logged once while it repeats. The user's own fetch, pull,
//! push or switch in the project stops a fetch of Noon's and goes first.

use super::*;
use crate::upstream_fetch::{Job, Outcome};
use std::collections::BTreeSet;
use std::sync::Mutex;

/// Normal pace, longest pause after failures, and the least time between two fetches
/// when a turn ends (the second after a failure).
const EVERY: Duration = Duration::from_secs(300);
const LONGEST: Duration = Duration::from_secs(3600);
const AFTER_TURN: Duration = Duration::from_secs(10);
const AFTER_FAILURE: Duration = Duration::from_secs(60);
/// The first one, this long after the runtime starts.
const START: Duration = Duration::from_secs(15);
const SCAN: Duration = Duration::from_secs(1);

/// Test-only: every pace above shortened to this many ms. Debug builds only.
fn pace(normal: Duration) -> Duration {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_TEST_UPSTREAM_FETCH_MS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        return normal.min(Duration::from_millis(ms));
    }
    normal
}

#[derive(Default)]
struct Watched {
    /// When the last one began, and when the next is due.
    last: Option<Instant>,
    next: Option<Instant>,
    failures: u32,
    failure: Option<String>,
}

struct Running {
    project: String,
    cancel: Arc<AtomicBool>,
    thread: std::thread::JoinHandle<()>,
}

#[derive(Default)]
pub(super) struct Upstream {
    born: Option<Instant>,
    scanned: Option<Instant>,
    projects: HashMap<String, Watched>,
    running: Option<Running>,
    /// Tasks whose workspace pushed since the runtime started.
    pushed: BTreeSet<String>,
    /// Held while a fetch of Noon's runs: the user's operation waits for it to stop.
    gate: Arc<Mutex<()>>,
}

impl Upstream {
    pub(super) fn turn_ended(&mut self, project: &str) {
        // An unknown project is due already.
        if let Some(watched) = self.projects.get_mut(project) {
            let gap = if watched.failures == 0 {
                AFTER_TURN
            } else {
                AFTER_FAILURE
            };
            let at = watched
                .last
                .map_or_else(Instant::now, |last| last + pace(gap));
            watched.next = Some(watched.next.map_or(at, |next| next.min(at)));
        }
    }
    /// A task's own Git finished in its workspace (Trace2): a push is remembered.
    pub(super) fn observed(&mut self, session: &str, observation: &crate::git_activity::Metadata) {
        if observation.source == "git_trace2"
            && observation.kind == "git_operation"
            && observation.value == "push:finished"
        {
            self.pushed.insert(session.to_owned());
        }
    }
    /// The user's operation starts in `project`: a fetch of Noon's there stops, and
    /// the operation takes what this returns before it runs Git.
    pub(super) fn give_way(&mut self, project: &str) -> Arc<Mutex<()>> {
        if let Some(watched) = self.projects.get_mut(project) {
            watched.failures = 0;
            let soon = Instant::now() + pace(EVERY);
            watched.next = watched.next.map(|next| next.min(soon));
        }
        match &self.running {
            Some(running) if running.project == project => {
                running.cancel.store(true, Ordering::SeqCst);
                Arc::clone(&self.gate)
            }
            _ => Arc::default(),
        }
    }
    pub(super) fn stop(&self) {
        if let Some(running) = &self.running {
            running.cancel.store(true, Ordering::SeqCst);
        }
    }
    pub(super) fn is_running(&self) -> bool {
        self.running
            .as_ref()
            .is_some_and(|r| !r.thread.is_finished())
    }
    /// A fetch ended: when the next is due.
    pub(super) fn done(&mut self, project: &str, result: Result<Outcome>) {
        if let Some(running) = self.running.take() {
            let _ = running.thread.join();
        }
        let watched = self.projects.entry(project.to_owned()).or_default();
        let wait = match result {
            Ok(_) => {
                watched.failures = 0;
                watched.failure = None;
                pace(EVERY)
            }
            Err(error) => {
                let error = format!("{error:#}");
                if watched.failure.as_deref() != Some(error.as_str()) {
                    diag!("fetching project {project}'s upstream: {error}");
                }
                watched.failure = Some(error);
                watched.failures = (watched.failures + 1).min(8);
                (pace(EVERY) * 2u32.pow(watched.failures)).min(LONGEST)
            }
        };
        let due = Instant::now() + wait;
        // A turn that ended meanwhile asked for one sooner.
        watched.next = Some(match watched.next {
            Some(next) if watched.failures == 0 => next.min(due),
            _ => due,
        });
    }
}

impl Server {
    pub(super) fn upstream_tick(&mut self) -> Result<()> {
        let born = *self.upstream.born.get_or_insert_with(Instant::now);
        if self.upstream.running.is_some()
            || !self.reconciling.is_empty()
            || born.elapsed() < pace(START)
            || self
                .upstream
                .scanned
                .is_some_and(|at| at.elapsed() < pace(SCAN))
        {
            return Ok(());
        }
        self.upstream.scanned = Some(Instant::now());
        let sessions = self.db.sessions()?;
        let projects: BTreeSet<&str> = sessions
            .iter()
            .filter(|s| !s.archived)
            .map(|s| s.project_id.as_str())
            .collect();
        self.upstream
            .projects
            .retain(|id, _| projects.contains(id.as_str()));
        self.upstream
            .pushed
            .retain(|id| sessions.iter().any(|s| s.id == *id && !s.archived));
        let now = Instant::now();
        // The one waiting longest first.
        let due = projects
            .into_iter()
            .filter(|p| !self.repository_operating(p, false))
            .filter_map(|p| {
                let next = self.upstream.projects.get(p).and_then(|w| w.next);
                next.is_none_or(|at| at <= now).then_some((next, p))
            })
            .min();
        let Some((_, project)) = due else {
            return Ok(());
        };
        let project = project.to_owned();
        let watched = self.upstream.projects.entry(project.clone()).or_default();
        watched.last = Some(now);
        watched.next = None;
        if let Err(error) = self.fetch_upstream(&project, &sessions) {
            self.upstream.done(&project, Err(error));
        }
        Ok(())
    }

    fn fetch_upstream(&mut self, project: &str, sessions: &[Session]) -> Result<()> {
        self.db.require_visible_project(project)?;
        let repository = crate::repository_identity::load_record(&self.db.0, project)?;
        let cancel = Arc::new(AtomicBool::new(false));
        let job = Job {
            root: repository.root().to_path_buf(),
            common: repository.common().to_path_buf(),
            branches: sessions
                .iter()
                .filter(|s| s.project_id == project && !s.archived)
                .map(|s| {
                    let pushed = s.push_target.is_some() || self.upstream.pushed.contains(&s.id);
                    (s.branch.clone(), pushed)
                })
                .collect(),
            cancel: Arc::clone(&cancel),
        };
        let (tx, gate, id) = (
            self.tx.clone(),
            Arc::clone(&self.upstream.gate),
            project.to_owned(),
        );
        let thread = std::thread::Builder::new()
            .name("atlas-upstream".into())
            .spawn(move || {
                let result = {
                    let _held = gate.lock().unwrap_or_else(|p| p.into_inner());
                    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                        crate::upstream_fetch::run(&job)
                    }))
                    .unwrap_or_else(|_| Err(anyhow::anyhow!("The fetch ended unexpectedly")))
                };
                let _ = tx.send(Message::Upstream(id, result));
            })?;
        self.upstream.running = Some(Running {
            project: project.to_owned(),
            cancel,
            thread,
        });
        Ok(())
    }
}
