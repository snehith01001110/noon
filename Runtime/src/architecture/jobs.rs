//! Runtime ownership of analysis workers (SM04). Each run is a child process in
//! its own process group, spawned like `workspace-create`. The owning `Job` kills
//! the group when dropped, and the control loop enforces the deadline. A reader
//! thread verifies the output off the control loop (checksum, full validation, and
//! HEAD and index re-check) and reports a `Completion`. Runs never use the
//! inspection lane, and every run, including a retry, gets a new generation.

use super::files;
use super::model::{Publication, Tier};
use super::worker::{self, ProfileInput, Status};
use crate::repository_identity::Repository;
use anyhow::{bail, Result};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant};

const MAX_ATTEMPTS: u32 = 3;
const RETRY_DELAY: Duration = Duration::from_millis(250);
const KEEP_GENERATIONS: usize = 2;

/// How a run ended, as observed by its reader thread, or a publication restored
/// from disk at startup.
#[derive(Debug, Clone)]
pub enum Outcome {
    /// Verified under its staging name; the control loop promotes it if still current.
    Published {
        pending: String,
        publication: Arc<Publication>,
        /// The full tier of the same run, when the worker completed it.
        full: Option<(String, Arc<Publication>)>,
        /// What the run took, from the full tier's status line (SM27).
        cost: Option<worker::RunCost>,
    },
    Changing,
    Failed {
        reason: &'static str,
        detail: String,
    },
    Restored(Arc<Publication>),
}

#[derive(Debug, Clone)]
pub struct Completion {
    pub project_id: String,
    pub generation: u64,
    pub outcome: Outcome,
}

/// A running worker. Dropping it kills the whole process group (the worker and its
/// Git children) and reaps it. The open stdin is the worker's lifeline: if the
/// runtime dies, the worker sees end of input and exits.
pub struct Job {
    child: Child,
    lifeline: Option<std::process::ChildStdin>,
    pub generation: u64,
    since: Instant,
    deadline: Duration,
}

impl Drop for Job {
    fn drop(&mut self) {
        unsafe {
            libc::kill(-(self.child.id() as i32), libc::SIGKILL);
        }
        self.lifeline.take();
        let until = Instant::now() + Duration::from_secs(3);
        loop {
            if !matches!(self.child.try_wait(), Ok(None)) {
                break;
            }
            if Instant::now() >= until {
                let _ = self.child.kill();
                let _ = self.child.wait();
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    Idle,
    Queued,
    Running,
    Retrying,
    Failed,
}

impl State {
    fn as_str(self) -> &'static str {
        match self {
            State::Idle => "idle",
            State::Queued => "queued",
            State::Running => "running",
            State::Retrying => "retrying",
            State::Failed => "failed",
        }
    }
}

/// What a refresh needs to know about the project.
#[derive(Clone)]
pub struct Target {
    pub project_id: String,
    pub name: String,
    pub identity: Repository,
}

#[derive(Default)]
struct Project {
    /// Known once the project has been refreshed in this runtime.
    target: Option<Target>,
    job: Option<Job>,
    /// Set from the newest file on disk at the first refresh.
    next_generation: Option<u64>,
    state: Option<State>,
    reason: Option<&'static str>,
    attempts: u32,
    retry_at: Option<Instant>,
    /// Consecutive runs that failed or timed out; reruns on reconciliation back
    /// off by them until a run completes or the user refreshes.
    failures: u32,
    /// A refresh arrived while a run was active or another project held the worker.
    wanted: bool,
    /// The last verified publication per tier; failures never replace these.
    structure: Option<Retained>,
    full: Option<Retained>,
    /// Hints from the repository (SM13.1), once the project has been refreshed.
    watch: Option<super::watch::Watch>,
    /// When the project's last run ended (completed, failed or timed out); hint
    /// pacing and reconciliation count from here.
    finished: Option<Instant>,
    /// Removed with its project (CL4): late reports are dropped rather than
    /// recreating its folder, until a refresh brings it back.
    forgotten: bool,
    /// Removed at least once in this runtime: any startup restore arriving
    /// later is stale (its folder is gone) and never shown.
    restores_stale: bool,
}

/// A retained publication and its header, built once rather than on every `read`.
struct Retained {
    publication: Arc<Publication>,
    header: Value,
}

impl Project {
    /// `base`, doubled for each consecutive failed run after the first, up to
    /// two hours: a repository past the deadline would otherwise be read
    /// whole every few minutes for as long as the project exists. One failure
    /// keeps the usual pace.
    fn backoff(&self, base: Duration) -> Duration {
        let doublings = self.failures.saturating_sub(1).min(16);
        (base * 2u32.pow(doublings))
            .min(Duration::from_secs(2 * 3600))
            .max(base)
    }
    fn retain(&mut self, publication: Arc<Publication>) {
        let slot = match publication.tier {
            Tier::Structure => &mut self.structure,
            Tier::Full => &mut self.full,
        };
        if slot
            .as_ref()
            .is_none_or(|current| current.publication.generation < publication.generation)
        {
            let header = super::store::header(&publication);
            *slot = Some(Retained {
                publication,
                header,
            });
        }
    }
}

type Notify = Arc<dyn Fn(Completion) + Send + Sync>;

/// Every project's analysis state. One worker runs at a time across all projects;
/// waiting projects start in request order.
pub struct Jobs {
    data: PathBuf,
    projects: BTreeMap<String, Project>,
    waiting: std::collections::VecDeque<String>,
    notify: Notify,
}

pub fn project_directory(data: &Path, project_id: &str) -> PathBuf {
    data.join("architecture-v1").join(project_id)
}

/// Removes one of Atlas's own map folders; never follows a link.
fn remove_folder(path: &Path) {
    if std::fs::symlink_metadata(path).is_ok_and(|m| m.is_dir()) {
        let _ = std::fs::remove_dir_all(path);
    }
}

/// At startup (CL4): delete map folders of projects that are gone or removed,
/// and the per-repository and per-project reading settings that no version
/// reads any more (SM27's toggle became automatic).
pub fn sweep(data: &Path, visible: &std::collections::BTreeSet<String>) {
    let root = data.join("architecture-v1");
    let Ok(entries) = std::fs::read_dir(&root) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name == "repositories" {
            remove_folder(&entry.path());
        } else if super::text::is_uuid(&name)
            && std::fs::symlink_metadata(entry.path()).is_ok_and(|m| m.is_dir())
        {
            if visible.contains(&name) {
                let _ = std::fs::remove_file(entry.path().join("settings.json"));
            } else {
                remove_folder(&entry.path());
            }
        }
    }
}

/// The last full map's run cost and profile (SM27).
const LAST_RUN: &str = "last_run.json";

/// The last full map's run, as `last_run.json` holds it.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct LastRun {
    generation: u64,
    profile: String,
    milliseconds: u64,
    peak_memory_bytes: u64,
}

fn read_project_file(data: &Path, project_id: &str, name: &str) -> Option<Value> {
    let dir = project_directory(data, project_id);
    // Only an existing directory: a read never creates one.
    if !dir.is_dir() {
        return None;
    }
    let dir = files::private_directory(&dir).ok()?;
    serde_json::from_slice(&files::read_plain(&dir, name, 4096)?).ok()
}

fn write_project_file(data: &Path, project_id: &str, name: &str, value: &Value) -> Result<()> {
    let dir = files::private_directory(&project_directory(data, project_id))?;
    files::write_plain(&dir, name, serde_json::to_string(value)?.as_bytes())
}

/// Compatibility reply for older clients. Repository reading is always automatic;
/// saved opt-outs from earlier versions no longer reduce its limits.
pub fn settings_reply(_data: &Path, _project_id: &str) -> Value {
    let limits = |l: super::inventory::Limits| {
        json!({
            "max_files": l.max_files,
            "max_kept_file_bytes": l.max_kept_file_bytes,
            "max_kept_bytes": l.max_kept_bytes,
        })
    };
    json!({
        "read_everything": true,
        "limits": {
            "default": limits(super::inventory::EVERYTHING_LIMITS),
            "everything": limits(super::inventory::EVERYTHING_LIMITS),
        },
    })
}

fn publications(data: &Path, project_id: &str) -> Result<std::fs::File> {
    files::private_directory(&project_directory(data, project_id).join("publications"))
}

impl Jobs {
    pub fn new(data: &Path, notify: impl Fn(Completion) + Send + Sync + 'static) -> Self {
        Self {
            data: data.to_path_buf(),
            projects: BTreeMap::new(),
            waiting: Default::default(),
            notify: Arc::new(notify),
        }
    }

    /// Loads each project's newest valid publication per tier off the control loop;
    /// results arrive as `Outcome::Restored` completions.
    pub fn restore(&self) {
        let root = self.data.join("architecture-v1");
        let notify = Arc::clone(&self.notify);
        let _ = std::thread::Builder::new()
            .name("atlas-architecture-restore".into())
            .spawn(move || {
                let Ok(projects) = std::fs::read_dir(&root) else {
                    return;
                };
                for project in projects.flatten() {
                    let project_id = project.file_name().to_string_lossy().into_owned();
                    if !super::text::is_uuid(&project_id) {
                        continue;
                    }
                    let Ok(dir) = files::existing_directory(&project.path().join("publications"))
                    else {
                        continue;
                    };
                    for tier in [Tier::Structure, Tier::Full] {
                        // Newest first; an unreadable file falls back to the one before it.
                        for (generation, name) in files::finals(&dir, tier)
                            .unwrap_or_default()
                            .into_iter()
                            .rev()
                        {
                            if let Ok((publication, _)) = files::read(&dir, &name) {
                                if publication.project_id == project_id
                                    && publication.generation == generation
                                {
                                    notify(Completion {
                                        project_id: project_id.clone(),
                                        generation,
                                        outcome: Outcome::Restored(Arc::new(publication)),
                                    });
                                    break;
                                }
                            }
                        }
                    }
                }
            });
    }

    fn deadline(profile: Duration) -> Duration {
        #[cfg(debug_assertions)]
        if let Some(ms) = std::env::var("ATLAS_ARCHITECTURE_DEADLINE_MS")
            .ok()
            .and_then(|v| v.parse::<u64>().ok())
        {
            return Duration::from_millis(ms.max(100));
        }
        profile
    }

    /// The runtime's data directory.
    pub fn data(&self) -> &Path {
        &self.data
    }

    fn busy(&self) -> bool {
        self.projects.values().any(|p| p.job.is_some())
    }

    /// Starts a run if the worker is free, otherwise queues one (coalescing repeats).
    pub fn refresh(&mut self, target: Target) -> Result<Value> {
        self.schedule(target, true)
    }

    /// `refresh`, or a rerun of the runtime's own (`explicit` false) that keeps
    /// the project's failure count, so reruns keep backing off.
    fn schedule(&mut self, target: Target, explicit: bool) -> Result<Value> {
        if !super::text::is_uuid(&target.project_id) {
            bail!("invalid project ID");
        }
        let id = target.project_id.clone();
        let busy = self.busy();
        let project = self.projects.entry(id.clone()).or_default();
        // A re-added project maps again from scratch.
        project.forgotten = false;
        if explicit {
            project.failures = 0;
        }
        if project.next_generation.is_none() {
            let dir = publications(&self.data, &id)?;
            // No run of this runtime exists for the project yet, so staging files are
            // leftovers of a previous runtime; they are never promoted.
            files::sweep_pending(&dir)?;
            project.next_generation = Some(files::latest_generation(&dir)?.unwrap_or(0) + 1);
        }
        if project.watch.is_none() {
            project.watch = Some(super::watch::Watch::start(
                target.identity.root(),
                target.identity.common(),
            ));
        }
        project.target = Some(target);
        if project.job.is_some() || project.retry_at.is_some() || busy {
            if !project.wanted && project.job.is_none() && project.retry_at.is_none() {
                self.waiting.push_back(id.clone());
            }
            project.wanted = true;
        } else {
            project.attempts = 0;
            Self::start(&self.data, &self.notify, project)?;
        }
        Ok(Self::describe(&self.projects[&id]))
    }

    /// `{structure?, full?, job}` with publication headers.
    pub fn read(&self, project_id: &str) -> Value {
        let empty = Project::default();
        let project = self.projects.get(project_id).unwrap_or(&empty);
        let mut reply = json!({"job": Self::describe(project)["job"]});
        if let Some(retained) = &project.structure {
            reply["structure"] = retained.header.clone();
        }
        if let Some(retained) = &project.full {
            reply["full"] = retained.header.clone();
        }
        // SM27: the project's settings, and the last full map's run cost.
        reply["settings"] = settings_reply(&self.data, project_id);
        // Only a well-formed record: a damaged file is left out.
        if let Some(last) = read_project_file(&self.data, project_id, LAST_RUN)
            .and_then(|v| serde_json::from_value::<LastRun>(v).ok())
        {
            reply["last_run"] = json!(last);
        }
        reply
    }

    /// Compatibility with older clients: the former toggle is now a no-op.
    pub fn set_read_everything(
        &mut self,
        project_id: &str,
        _root: &Path,
        _enabled: bool,
    ) -> Result<Value> {
        if !super::text::is_uuid(project_id) {
            bail!("invalid project ID");
        }
        Ok(settings_reply(&self.data, project_id))
    }

    /// The default tier's publication (PROTOCOL "Default tier"): `full` when
    /// its generation is at or above the structure tier's, else `structure`.
    pub fn current(&self, project_id: &str) -> Result<Arc<Publication>, super::store::MethodError> {
        let project = self.projects.get(project_id);
        let structure = project.and_then(|p| p.structure.as_ref());
        let full = project.and_then(|p| p.full.as_ref());
        match (structure, full) {
            (Some(s), Some(f)) if f.publication.generation < s.publication.generation => {
                Ok(s.publication.clone())
            }
            (_, Some(f)) => Ok(f.publication.clone()),
            (Some(s), None) => Ok(s.publication.clone()),
            (None, None) => Err(super::store::MethodError::NoPublication),
        }
    }

    /// A retained publication by ID.
    pub fn publication(
        &self,
        project_id: &str,
        publication_id: &str,
    ) -> Result<Arc<Publication>, super::store::MethodError> {
        let project = self.projects.get(project_id);
        let retained: Vec<&Arc<Publication>> = project
            .into_iter()
            .flat_map(|p| p.structure.iter().chain(p.full.iter()))
            .map(|r| &r.publication)
            .collect();
        if retained.is_empty() {
            return Err(super::store::MethodError::NoPublication);
        }
        retained
            .into_iter()
            .find(|p| p.publication_id == publication_id)
            .cloned()
            .ok_or(super::store::MethodError::StalePublication)
    }

    fn describe(project: &Project) -> Value {
        let generation = project
            .job
            .as_ref()
            .map(|job| job.generation)
            .unwrap_or(project.next_generation.unwrap_or(1).saturating_sub(1));
        let state = match (project.job.is_some(), project.wanted, project.state) {
            (true, true, _) => State::Queued,
            (true, false, _) => State::Running,
            (false, true, _) => State::Queued,
            (false, false, state) => state.unwrap_or(State::Idle),
        };
        let mut job = json!({"generation": generation, "state": state.as_str()});
        if let Some(reason) = project.reason {
            job["reason"] = json!(reason);
        }
        if project.job.is_some() {
            job["tier_running"] = json!(Tier::Structure.as_str());
        }
        json!({"generation": generation, "job": job})
    }

    fn start(data: &Path, notify: &Notify, project: &mut Project) -> Result<()> {
        let target = project
            .target
            .clone()
            .expect("a started project has a target");
        let generation = project.next_generation.unwrap_or(1);
        project.next_generation = Some(generation + 1);
        project.retry_at = None;
        // Hints so far are covered by this run; later ones start another.
        if let Some(watch) = &project.watch {
            watch.run_started();
        }
        let directory = project_directory(data, &target.project_id);
        let profile = worker::EVERYTHING_PROFILE;
        let deadline = Self::deadline(worker::EVERYTHING_DEADLINE);
        let input = worker::Input {
            project_id: target.project_id.clone(),
            generation,
            run_id: uuid::Uuid::new_v4().to_string(),
            name: target.name.clone(),
            repository_identity: target.identity.clone(),
            profile: ProfileInput {
                id: profile.0.into(),
                version: profile.1,
                limits: None,
            },
            output_dir: directory.join("publications"),
            cache_dir: directory.join("cache"),
            deadline_ms: deadline.as_millis() as u64,
        };
        match spawn(&input, deadline, Arc::clone(notify)) {
            Ok(job) => {
                project.job = Some(job);
                project.state = Some(State::Running);
                project.reason = None;
                Ok(())
            }
            Err(error) => {
                // A run that could not start ends now, so pacing holds the retry.
                project.finished = Some(Instant::now());
                project.state = Some(State::Failed);
                project.reason = Some("worker_failed");
                Err(error)
            }
        }
    }

    /// Applies a reader thread's report. A report for a generation that is no
    /// longer running is stale: its files are removed and nothing else changes.
    pub fn complete(&mut self, completion: Completion) {
        if let Outcome::Restored(publication) = completion.outcome {
            let project = self.projects.entry(completion.project_id).or_default();
            if !project.forgotten && !project.restores_stale {
                project.retain(publication);
            }
            return;
        }
        let Some(project) = self.projects.get_mut(&completion.project_id) else {
            return;
        };
        if project.forgotten {
            return;
        }
        let current = project
            .job
            .as_ref()
            .is_some_and(|job| job.generation == completion.generation);
        let dir = publications(&self.data, &completion.project_id);
        if !current {
            if let Ok(dir) = &dir {
                let _ = files::remove_generation(dir, completion.generation);
            }
            return;
        }
        project.job = None;
        project.finished = Some(Instant::now());
        // Only the current run's verified staging file becomes a publication.
        let outcome = match (completion.outcome, &dir) {
            (
                Outcome::Published {
                    pending,
                    publication,
                    full,
                    cost,
                },
                Ok(dir),
            ) => {
                let name = files::file_name(completion.generation, publication.tier);
                match files::promote(dir, &pending, &name) {
                    Ok(()) => {
                        // The structure tier stands on its own; a full tier that
                        // cannot be promoted is dropped with a diagnostic.
                        let full = full.and_then(|(pending, publication)| {
                            let name = files::file_name(completion.generation, publication.tier);
                            match files::promote(dir, &pending, &name) {
                                Ok(()) => Some((pending, publication)),
                                Err(error) => {
                                    diag!("architecture full tier not promoted: {error}");
                                    None
                                }
                            }
                        });
                        Outcome::Published {
                            pending,
                            publication,
                            full,
                            cost,
                        }
                    }
                    Err(error) => Outcome::Failed {
                        reason: "worker_failed",
                        detail: error.to_string(),
                    },
                }
            }
            (Outcome::Published { .. }, Err(error)) => Outcome::Failed {
                reason: "worker_failed",
                detail: error.to_string(),
            },
            (outcome, _) => outcome,
        };
        // No run of this project is current now, so any staging file is a leftover.
        if let Ok(dir) = &dir {
            let _ = files::sweep_pending(dir);
        }
        match outcome {
            Outcome::Published {
                publication,
                full,
                cost,
                ..
            } => {
                project.state = Some(State::Idle);
                project.reason = None;
                project.attempts = 0;
                project.failures = 0;
                project.retain(publication);
                if let Some((_, full)) = full {
                    // SM27: the cost of the run that produced this full map, with its
                    // profile, for Map coverage.
                    if let Some(cost) = cost {
                        let last = json!({
                            "generation": full.generation,
                            "profile": full.profile.id,
                            "milliseconds": cost.milliseconds,
                            "peak_memory_bytes": cost.peak_memory_bytes,
                        });
                        let _ =
                            write_project_file(&self.data, &completion.project_id, LAST_RUN, &last);
                    }
                    project.retain(full);
                }
                if let Ok(dir) = &dir {
                    let _ = files::prune(dir, KEEP_GENERATIONS);
                }
            }
            Outcome::Changing => {
                project.attempts += 1;
                if project.attempts < MAX_ATTEMPTS {
                    project.state = Some(State::Retrying);
                    project.reason = Some("repository_changing");
                    project.retry_at = Some(Instant::now() + RETRY_DELAY);
                    return;
                }
                project.state = Some(State::Failed);
                project.reason = Some("repository_changing");
                project.failures += 1;
            }
            Outcome::Failed { reason, detail } => {
                // The runtime's stderr is the app's bounded diagnostic stream.
                diag!(
                    "architecture analysis of project {} failed ({reason}): {detail}",
                    completion.project_id
                );
                project.state = Some(State::Failed);
                project.reason = Some(reason);
                project.failures += 1;
            }
            Outcome::Restored(_) => unreachable!("handled above"),
        }
        if project.wanted {
            project.wanted = false;
            self.waiting.push_back(completion.project_id);
        }
        self.start_next();
    }

    /// Starts the next waiting project if the worker is free.
    fn start_next(&mut self) {
        while !self.busy() {
            let Some(id) = self.waiting.pop_front() else {
                return;
            };
            let Some(project) = self.projects.get_mut(&id) else {
                continue;
            };
            if project.retry_at.is_some() || project.target.is_none() {
                continue;
            }
            project.wanted = false;
            project.attempts = 0;
            let _ = Self::start(&self.data, &self.notify, project);
        }
    }

    /// Enforces deadlines and starts due retries. Call from the control loop.
    pub fn tick(&mut self) {
        let ids: Vec<String> = self.projects.keys().cloned().collect();
        for id in &ids {
            let project = self.projects.get_mut(id).expect("listed above");
            if let Some(job) = &project.job {
                if job.since.elapsed() > job.deadline {
                    let generation = job.generation;
                    project.job = None; // kills the process group
                    project.finished = Some(Instant::now());
                    project.state = Some(State::Failed);
                    project.reason = Some("timeout");
                    project.failures += 1;
                    if let Ok(dir) = publications(&self.data, id) {
                        let _ = files::remove_generation(&dir, generation);
                    }
                    if project.wanted {
                        project.wanted = false;
                        self.waiting.push_back(id.clone());
                    }
                }
            }
        }
        // A due retry takes the worker before waiting projects.
        if !self.busy() {
            for id in &ids {
                let project = self.projects.get_mut(id).expect("listed above");
                if project.retry_at.is_some_and(|at| Instant::now() >= at) {
                    let _ = Self::start(&self.data, &self.notify, project);
                    break;
                }
            }
        }
        // Waiting projects take the worker before hint-driven runs.
        self.start_next();
        // Refresh on change (SM13.1): settled hints, or reconciliation, both paced
        // from the end of the project's last run. A refresh while the worker is
        // busy queues behind the waiting projects.
        let now = Instant::now();
        let due: Vec<String> = self
            .projects
            .iter()
            .filter(|(_, p)| {
                p.target.is_some() && p.job.is_none() && !p.wanted && p.retry_at.is_none()
            })
            .filter_map(|(id, p)| {
                let watch = p.watch.as_ref()?;
                let since = p.finished.map(|f| now.duration_since(f));
                // After a failed run, changes retry at the reconciliation pace;
                // both paces back off after consecutive failures.
                let pace = if p.state == Some(State::Failed) {
                    p.backoff(super::watch::RECONCILE_LOST)
                } else {
                    super::watch::min_interval()
                };
                let hinted = watch.due() && since.is_none_or(|s| s >= pace);
                let reconcile = since.is_some_and(|s| s >= p.backoff(watch.reconcile_interval()));
                (hinted || reconcile).then(|| id.clone())
            })
            .collect();
        for id in due {
            if let Some(target) = self.projects.get(&id).and_then(|p| p.target.clone()) {
                let _ = self.schedule(target, false);
            }
        }
        self.start_next();
    }

    /// A removed project stops: its worker is killed, its watch dropped and it no
    /// longer reports a status. Its generation counter and retained publications
    /// stay, so a re-add continues numbering and shows the last map at once.
    pub fn remove(&mut self, project_id: &str) {
        self.waiting.retain(|id| id != project_id);
        if let Some(project) = self.projects.get_mut(project_id) {
            project.job = None;
            project.target = None;
            project.wanted = false;
            project.retry_at = None;
            project.attempts = 0;
            project.state = Some(State::Idle);
            project.reason = None;
            if let Some(watch) = project.watch.take() {
                watch.retire();
            }
        }
    }

    /// A removed project's map goes too (CL4): its run stops, its retained
    /// publications are dropped and its folder (publications, cache, last run)
    /// is deleted. Generation numbering continues if it is added again.
    pub fn forget(&mut self, project_id: &str) {
        self.remove(project_id);
        // An entry even when nothing was refreshed yet, so a startup restore
        // that arrives after the removal is ignored.
        let project = self.projects.entry(project_id.to_owned()).or_default();
        project.structure = None;
        project.full = None;
        project.forgotten = true;
        project.restores_stale = true;
        if super::text::is_uuid(project_id) {
            remove_folder(&project_directory(&self.data, project_id));
        }
    }

    /// Every refreshed project's job generation and state, for the app to notice
    /// changes without polling each project (SM13.1). Removed and merely restored
    /// projects are not listed.
    pub fn statuses(&self) -> Value {
        let mut out = serde_json::Map::new();
        for (id, project) in self.projects.iter().filter(|(_, p)| p.target.is_some()) {
            let job = &Self::describe(project)["job"];
            out.insert(
                id.clone(),
                json!({"generation": job["generation"], "state": job["state"]}),
            );
        }
        Value::Object(out)
    }

    /// Kills every worker. Called on runtime shutdown.
    pub fn shutdown(&mut self) {
        self.waiting.clear();
        for project in self.projects.values_mut() {
            project.job = None;
            project.retry_at = None;
            project.wanted = false;
        }
    }
}

/// Spawns `atlas-runtime analyze` for `input` and a reader thread that reports
/// through `notify`.
pub fn spawn(input: &worker::Input, deadline: Duration, notify: Notify) -> Result<Job> {
    let mut command = Command::new(std::env::current_exe()?);
    command
        .arg("analyze")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .process_group(0);
    crate::workspace::clean_git(&mut command);
    let mut child = command.spawn()?;
    let mut stdin = child.stdin.take().expect("piped stdin");
    // The input line is written and stdin stays open as the worker's lifeline.
    let written = writeln!(stdin, "{}", serde_json::to_string(input)?).and_then(|()| stdin.flush());
    let stdout = child.stdout.take().expect("piped stdout");
    let mut stderr = child.stderr.take().expect("piped stderr");
    let job = Job {
        child,
        lifeline: Some(stdin),
        generation: input.generation,
        since: Instant::now(),
        deadline,
    };
    written?;
    let project_id = input.project_id.clone();
    let generation = input.generation;
    let pending = files::pending_name(input.generation, &input.run_id);
    let pending_full = files::pending_tier_name(input.generation, &input.run_id, Tier::Full);
    let output_dir = input.output_dir.clone();
    let identity = input.repository_identity.clone();
    std::thread::Builder::new()
        .name("atlas-architecture-job".into())
        .spawn(move || {
            // stderr closes only when the worker exits; keep a bounded diagnostic.
            let mut diagnostic = Vec::new();
            let mut buffer = [0u8; 4096];
            while let Ok(n) = stderr.read(&mut buffer) {
                if n == 0 {
                    break;
                }
                if diagnostic.len() < 8192 {
                    diagnostic.extend_from_slice(&buffer[..n.min(8192 - diagnostic.len())]);
                }
            }
            let mut status = Vec::new();
            let read = stdout
                .take(worker::STATUS_LIMIT as u64 + 1)
                .read_to_end(&mut status);
            let outcome = match read {
                Ok(_) => verify(
                    &status,
                    &diagnostic,
                    generation,
                    (&pending, &pending_full),
                    &project_id,
                    &output_dir,
                    &identity,
                ),
                Err(error) => Outcome::Failed {
                    reason: "worker_failed",
                    detail: error.to_string(),
                },
            };
            if !matches!(outcome, Outcome::Published { .. }) {
                if let Ok(dir) = files::existing_directory(&output_dir) {
                    let _ = files::remove_generation(&dir, generation);
                }
            }
            notify(Completion {
                project_id,
                generation,
                outcome,
            });
        })?;
    Ok(job)
}

/// Checks the status line, the written file and the repository it describes.
fn verify(
    status: &[u8],
    diagnostic: &[u8],
    generation: u64,
    (pending, pending_full): (&str, &str),
    project_id: &str,
    output_dir: &Path,
    identity: &Repository,
) -> Outcome {
    let failed = |reason: &'static str, detail: String| Outcome::Failed { reason, detail };
    if status.len() > worker::STATUS_LIMIT {
        return failed("invalid_output", "status output exceeds 16 KiB".into());
    }
    let lines: Vec<&[u8]> = status
        .split(|b| *b == b'\n')
        .filter(|l| !l.is_empty())
        .collect();
    // The structure line, then the full tier's when the worker completed it.
    let (line, full_line) = match lines.as_slice() {
        [line] => (*line, None),
        [line, full] => (*line, Some(*full)),
        [] => {
            return failed(
                "worker_failed",
                format!(
                    "worker ended without a status line: {}",
                    String::from_utf8_lossy(diagnostic)
                ),
            )
        }
        _ => {
            return failed(
                "invalid_output",
                "worker printed more than two status lines".into(),
            )
        }
    };
    let Ok(status) = serde_json::from_slice::<Status>(line) else {
        return failed("invalid_output", "malformed status line".into());
    };
    if status.tier != Tier::Structure.as_str() {
        return failed("invalid_output", "unexpected tier in status line".into());
    }
    match status.status.as_str() {
        "repository_changing" if full_line.is_none() => return Outcome::Changing,
        "too_many_files" if full_line.is_none() => {
            return failed(
                "too_many_files",
                "the repository lists more files than the analysis admits".into(),
            )
        }
        "ok" => {}
        _ => return failed("invalid_output", "unknown status".into()),
    }
    let (Some(output), Some(sha256), Some(head), Some(index_sha256)) = (
        status.output,
        status.sha256,
        status.head,
        status.index_sha256,
    ) else {
        return failed("invalid_output", "incomplete status line".into());
    };
    if output != pending {
        return failed("invalid_output", "status names an unexpected file".into());
    }
    let dir = match files::private_directory(output_dir) {
        Ok(dir) => dir,
        Err(error) => return failed("worker_failed", error.to_string()),
    };
    let (publication, checksum) = match files::read(&dir, &output) {
        Ok(read) => read,
        Err(error) => return failed("invalid_output", error.to_string()),
    };
    if checksum != sha256
        || publication.generation != generation
        || publication.project_id != project_id
        || publication.tier != Tier::Structure
    {
        return failed(
            "invalid_output",
            "publication does not match its status line".into(),
        );
    }
    // A full tier must come from the same capture as the structure tier.
    let mut cost = None;
    let full = match full_line {
        None => None,
        Some(line) => {
            let Ok(full) = serde_json::from_slice::<Status>(line) else {
                return failed("invalid_output", "malformed full status line".into());
            };
            let same_capture = full.tier == Tier::Full.as_str()
                && full.status == "ok"
                && full.output.as_deref() == Some(pending_full)
                && full.head.as_ref() == Some(&head)
                && full.index_sha256.as_ref() == Some(&index_sha256);
            cost = full.run;
            let Some(full_sha256) = full.sha256.filter(|_| same_capture) else {
                return failed(
                    "invalid_output",
                    "full status line does not match the run".into(),
                );
            };
            let (full_publication, full_checksum) = match files::read(&dir, pending_full) {
                Ok(read) => read,
                Err(error) => return failed("invalid_output", error.to_string()),
            };
            if full_checksum != full_sha256
                || full_publication.generation != generation
                || full_publication.project_id != project_id
                || full_publication.tier != Tier::Full
                || full_publication.input_fingerprint != publication.input_fingerprint
            {
                return failed(
                    "invalid_output",
                    "full publication does not match its status line".into(),
                );
            }
            Some((pending_full.to_owned(), Arc::new(full_publication)))
        }
    };
    // The repository must still be what the worker captured.
    let deadline = Instant::now() + Duration::from_secs(10);
    let current = (|| -> Result<(String, String)> {
        identity.validate_until(deadline)?;
        let git = super::inventory::reader(identity.root(), identity.common(), deadline)?;
        let (unborn, head, _) =
            git.status_bytes(&["rev-parse", "--verify", "--quiet", "HEAD"], 4096)?;
        let head = if unborn {
            String::new()
        } else {
            String::from_utf8(head)?.trim().to_owned()
        };
        // The index as the inventory hashes it: the streamed `ls-files --stage`
        // output, so its length is no limit (SM27).
        let mut digest = <sha2::Sha256 as sha2::Digest>::new();
        git.records(
            &[
                "-c",
                "core.excludesFile=/dev/null",
                "ls-files",
                "--stage",
                "-z",
            ],
            None,
            64 * 1024,
            10,
            &mut |record| {
                sha2::Digest::update(&mut digest, record);
                sha2::Digest::update(&mut digest, [0u8]);
                true
            },
        )?;
        Ok((head, format!("{:x}", sha2::Digest::finalize(digest))))
    })();
    match current {
        Ok((now_head, now_index)) if now_head == head && now_index == index_sha256 => {
            Outcome::Published {
                pending: output,
                publication: Arc::new(publication),
                full,
                cost,
            }
        }
        Ok(_) => Outcome::Changing,
        Err(error) => failed("worker_failed", error.to_string()),
    }
}
