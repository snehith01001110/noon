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
use std::io::{BufRead, Read, Write};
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
    /// The structure tier, verified while the run goes on to the full tier (SF1);
    /// the control loop promotes it at once if the run is still current.
    StructureReady {
        pending: String,
        publication: Arc<Publication>,
    },
    /// The structure tier verified and the repository was unchanged, then the full
    /// tier failed (SF1): the worker stopped after the structure line, or its full
    /// line or file didn't verify. The structure tier is kept; the run fails.
    FullFailed {
        pending: String,
        publication: Arc<Publication>,
        reason: &'static str,
        detail: String,
    },
    /// Verified under its staging name; the control loop promotes it if still current.
    Published {
        pending: String,
        publication: Arc<Publication>,
        /// The full tier of the same run, when the worker completed it.
        full: Option<(String, Arc<Publication>)>,
        /// What the run took, from the full tier's status line (SM27).
        cost: Option<worker::RunCost>,
        /// The capture's checked digest and the worker's analysis key (P0.13),
        /// for the next run's check.
        stamps: Option<Box<worker::Expected>>,
    },
    Changing,
    /// P0.13: a run the runtime started on its own found nothing changed since
    /// the last map; that map stays current.
    Unchanged,
    Failed {
        reason: &'static str,
        detail: String,
    },
    Restored(Arc<Publication>),
    /// Every publication of the previous runtime has been restored (P0.13): runs
    /// may start, each checking the map it restored.
    RestoreFinished,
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
    /// The worker's latest progress report (P0.8), kept by its reader thread.
    progress: Arc<std::sync::Mutex<Option<super::progress::Report>>>,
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
    /// The generation whose structure tier was promoted before its run ended (SF1);
    /// that run's full tier is what remains, and its end doesn't promote it again.
    structure_ready: Option<u64>,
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
    /// The user cancelled its run (P0.8): no hint or reconciliation starts
    /// another until the project is refreshed again.
    cancelled: bool,
    /// P0.13: what the newest full map was made from (persisted beside it in
    /// `verified.json`); a run the runtime starts on its own checks it first.
    verified: Option<worker::Expected>,
    /// AC1: the publication whose names `owners.json` holds.
    owners_written: Option<String>,
    /// The next run was asked for by the user, who always gets a full analysis.
    explicit_run: bool,
    /// The running run was the user's (its `repository_changing` retries are too).
    running_explicit: bool,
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
    /// The previous runtime's publications are in (P0.13): until then refreshes
    /// queue, so each run checks the map it restores rather than analyzing.
    restored: bool,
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

/// AC1: each entity's name by id for the current map, for the agents' facts
/// (the code graph names a file's owner by id; the facts run apart from the
/// runtime and can't load a publication in their time).
pub const OWNERS: &str = "owners.json";
/// The names file stays under this; past it the names are cut (`truncated`).
pub const OWNERS_BYTES: usize = 1024 * 1024;

/// `owners.json`: `{publication_id, names: {id: name}, truncated}`.
pub fn owner_names(publication: &Publication) -> Value {
    let mut names = serde_json::Map::new();
    let (mut bytes, mut truncated) = (64 + publication.publication_id.len(), false);
    for entity in &publication.entities {
        // Each entry's JSON: its quoted id and name, a colon and a comma.
        bytes += entity.id.len() + entity.name.len() + 6;
        if bytes > OWNERS_BYTES {
            truncated = true;
            break;
        }
        names.insert(entity.id.clone(), json!(entity.name));
    }
    json!({"publication_id": publication.publication_id, "names": names, "truncated": truncated})
}

/// The last full map's run cost and profile (SM27).
const LAST_RUN: &str = "last_run.json";
/// What the newest full map was made from (P0.13): its generation, stamps
/// digest and analysis key.
const VERIFIED: &str = "verified.json";

/// The last full map's run, as `last_run.json` holds it.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct LastRun {
    generation: u64,
    profile: String,
    milliseconds: u64,
    peak_memory_bytes: u64,
}

/// P0.9: how each run ended, newest last (`runs.jsonl`): at most `RUNS_KEPT`
/// records, for Map coverage and a diagnostics bundle.
const RUNS: &str = "runs.jsonl";
const RUNS_KEPT: usize = 50;
/// Generous beside 50 records of at most a few hundred bytes each, so a long
/// history is never dropped for its size.
const RUNS_BYTES: usize = 256 * 1024;
const DETAIL_CHARS: usize = 300;

/// One run's record. `outcome` is `complete`, `structure_only`, `changing`,
/// `failed` or `cancelled`; `tiers` the tiers this run published; `detail` a
/// failure's own text, clipped, with the home folder written `~`.
fn run_record(
    generation: u64,
    duration: Option<Duration>,
    outcome: &str,
    reason: Option<&str>,
    detail: Option<&str>,
    tiers: &[&str],
    peak_memory_bytes: Option<u64>,
) -> Value {
    let ended = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    let mut record = json!({
        "generation": generation,
        "ended_at_ms": ended,
        "outcome": outcome,
        "tiers": tiers,
        "runtime_version": env!("CARGO_PKG_VERSION"),
    });
    if let Some(duration) = duration {
        record["duration_ms"] = json!(duration.as_millis() as u64);
    }
    if let Some(reason) = reason {
        record["reason"] = json!(reason);
    }
    if let Some(detail) = detail.filter(|d| !d.is_empty()) {
        record["detail"] = json!(redacted_detail(detail));
    }
    if let Some(peak) = peak_memory_bytes {
        record["peak_memory_bytes"] = json!(peak);
    }
    record
}

/// A failure's text for a record: at most `DETAIL_CHARS` characters, control
/// characters as spaces (so escaping never grows a record), the home folder
/// written `~`.
fn redacted_detail(detail: &str) -> String {
    let mut text: String = detail
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    if let Ok(home) = std::env::var("HOME") {
        text = home_redacted(&text, home.trim_end_matches('/'));
    }
    match text.char_indices().nth(DETAIL_CHARS) {
        Some((at, _)) => format!("{}…", &text[..at]),
        None => text,
    }
}

/// `text` with `home` written `~` where it ends a name, so `/Users/ann` never
/// shortens `/Users/anne`.
fn home_redacted(text: &str, home: &str) -> String {
    if home.len() < 2 {
        return text.to_owned();
    }
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find(home) {
        let after = &rest[at + home.len()..];
        let ends = after
            .chars()
            .next()
            .is_none_or(|c| !(c.is_ascii_alphanumeric() || "._-".contains(c)));
        out.push_str(&rest[..at]);
        out.push_str(if ends { "~" } else { home });
        rest = after;
    }
    out.push_str(rest);
    out
}

/// Appends `record`, keeping the newest `RUNS_KEPT`. A damaged line is dropped.
fn record_run(data: &Path, project_id: &str, record: Value) {
    let Ok(dir) = files::private_directory(&project_directory(data, project_id)) else {
        return;
    };
    let mut lines: Vec<Vec<u8>> = files::read_plain(&dir, RUNS, RUNS_BYTES)
        .map(|body| {
            body.split(|b| *b == b'\n')
                .filter(|line| serde_json::from_slice::<Value>(line).is_ok_and(|v| v.is_object()))
                .map(<[u8]>::to_vec)
                .collect()
        })
        .unwrap_or_default();
    // Unchanged runs coalesce into one record (P0.13: reconciliation finds most
    // repositories unchanged every few minutes), counting them.
    let unchanged = |line: &[u8]| {
        serde_json::from_slice::<Value>(line).is_ok_and(|v| v["outcome"] == "unchanged")
    };
    let mut record = record;
    if record["outcome"] == "unchanged" && lines.last().is_some_and(|l| unchanged(l)) {
        let previous: Value = serde_json::from_slice(&lines.pop().unwrap()).unwrap_or_default();
        record["count"] = json!(previous["count"].as_u64().unwrap_or(1) + 1);
    }
    lines.push(record.to_string().into_bytes());
    let mut body = Vec::new();
    for line in &lines[lines.len().saturating_sub(RUNS_KEPT)..] {
        body.extend_from_slice(line);
        body.push(b'\n');
    }
    let _ = files::write_plain(&dir, RUNS, &body);
}

/// The project's run records, newest first (`project.architecture.runs`).
pub fn runs(data: &Path, project_id: &str) -> Vec<Value> {
    let dir = project_directory(data, project_id);
    // Only an existing directory: a read never creates one.
    if !super::text::is_uuid(project_id) || !dir.is_dir() {
        return Vec::new();
    }
    let Ok(dir) = files::private_directory(&dir) else {
        return Vec::new();
    };
    let mut records: Vec<Value> = files::read_plain(&dir, RUNS, RUNS_BYTES)
        .map(|body| {
            body.split(|b| *b == b'\n')
                .filter_map(|line| serde_json::from_slice::<Value>(line).ok())
                .filter(Value::is_object)
                .collect()
        })
        .unwrap_or_default();
    records.reverse();
    records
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
            // P0.12: past `max_files` a map keeps the files that rank first.
            "max_listed": l.max_files * super::inventory::LISTED_FACTOR,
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
            restored: false,
        }
    }

    /// Loads each project's newest valid publication per tier off the control loop;
    /// results arrive as `Outcome::Restored` completions.
    pub fn restore(&self) {
        let root = self.data.join("architecture-v1");
        let notify = Arc::clone(&self.notify);
        let finished = Arc::clone(&self.notify);
        let spawned = std::thread::Builder::new()
            .name("atlas-architecture-restore".into())
            .spawn(move || {
                // However the restore ends, runs may start afterwards.
                struct Finished(Notify);
                impl Drop for Finished {
                    fn drop(&mut self) {
                        (self.0)(Completion {
                            project_id: String::new(),
                            generation: 0,
                            outcome: Outcome::RestoreFinished,
                        });
                    }
                }
                let _finished = Finished(finished);
                // Debug runtimes can hold the restore back (P0.13's launch test).
                #[cfg(debug_assertions)]
                if let Some(ms) = std::env::var("ATLAS_ARCHITECTURE_RESTORE_DELAY_MS")
                    .ok()
                    .and_then(|v| v.parse::<u64>().ok())
                {
                    std::thread::sleep(Duration::from_millis(ms.min(10_000)));
                }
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
        if spawned.is_err() {
            (self.notify)(Completion {
                project_id: String::new(),
                generation: 0,
                outcome: Outcome::RestoreFinished,
            });
        }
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

    /// A map is being made: the code graph's base work pauses meanwhile (LM2).
    pub fn is_busy(&self) -> bool {
        self.busy()
    }

    /// LM2: the code graph base each project should follow, its newest full map,
    /// for projects refreshed in this runtime (their repository is known).
    pub fn bases(&self) -> Vec<crate::codegraph::base::Request> {
        self.projects
            .iter()
            .filter(|(_, p)| !p.forgotten)
            .filter_map(|(id, p)| {
                let (target, full) = (p.target.as_ref()?, p.full.as_ref()?);
                Some(crate::codegraph::base::Request {
                    project: id.clone(),
                    generation: full.publication.generation,
                    publication_id: full.publication.publication_id.clone(),
                    root: target.identity.root().to_path_buf(),
                    common: target.identity.common().to_path_buf(),
                })
            })
            .collect()
    }

    /// Starts a run if the worker is free, otherwise queues one (coalescing repeats).
    /// An `automatic` refresh (the app's own: at launch, after a task ends) leaves
    /// a cancelled project alone (P0.8); only the user's maps it again.
    pub fn refresh(&mut self, target: Target, automatic: bool) -> Result<Value> {
        if automatic
            && self
                .projects
                .get(&target.project_id)
                .is_some_and(|p| p.cancelled)
        {
            return Ok(self.describe_id(&target.project_id));
        }
        // P0.13: the app's own refresh checks the last map first; the user's
        // analyzes in full.
        self.schedule(target, !automatic)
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
            project.cancelled = false;
        }
        project.explicit_run |= explicit;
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
        if project.job.is_some() || project.retry_at.is_some() || busy || !self.restored {
            if !project.wanted && project.job.is_none() && project.retry_at.is_none() {
                self.waiting.push_back(id.clone());
            }
            project.wanted = true;
        } else {
            project.attempts = 0;
            Self::start(&self.data, &self.notify, project)?;
        }
        Ok(self.describe_id(&id))
    }

    /// P0.8: stops the project's run, or takes it out of the queue or its retry.
    /// Published maps stay (a structure tier this run already published too,
    /// SF1); the run's staging files go. It ends `idle` with reason
    /// `cancelled`, and no hint or reconciliation starts another run until the
    /// project is refreshed again by the user (an `automatic` refresh doesn't).
    /// Nothing to cancel changes nothing.
    pub fn cancel(&mut self, project_id: &str) -> Result<Value> {
        if !super::text::is_uuid(project_id) {
            bail!("invalid project ID");
        }
        self.waiting.retain(|id| id != project_id);
        if let Some(project) = self.projects.get_mut(project_id) {
            let active = project.job.is_some() || project.wanted || project.retry_at.is_some();
            if let Some(job) = project.job.take() {
                let generation = job.generation;
                let tiers: &[&str] = if project.structure_ready == Some(generation) {
                    &["structure"]
                } else {
                    &[]
                };
                record_run(
                    &self.data,
                    project_id,
                    run_record(
                        generation,
                        Some(job.since.elapsed()),
                        "cancelled",
                        None,
                        None,
                        tiers,
                        None,
                    ),
                );
                drop(job); // kills the process group and reaps it
                if let Ok(dir) = publications(&self.data, project_id) {
                    let _ = files::remove_pending_generation(&dir, generation);
                    // A write the kill interrupted; only this project's worker writes here.
                    let _ = files::sweep_temporaries(&dir);
                    let _ = files::prune(&dir, KEEP_GENERATIONS);
                }
            }
            project.wanted = false;
            project.retry_at = None;
            project.attempts = 0;
            if active {
                project.finished = Some(Instant::now());
                project.state = Some(State::Idle);
                project.reason = Some("cancelled");
                project.cancelled = true;
            }
        }
        self.start_next();
        Ok(self.describe_id(project_id))
    }

    /// `describe` with the project's place in the queue.
    fn describe_id(&self, project_id: &str) -> Value {
        let empty = Project::default();
        let project = self.projects.get(project_id).unwrap_or(&empty);
        Self::describe(project, self.ahead(project_id))
    }

    /// P0.8: how many runs start before a waiting project's (the one running,
    /// then those queued before it); None when it isn't waiting.
    fn ahead(&self, project_id: &str) -> Option<usize> {
        let position = self.waiting.iter().position(|id| id == project_id)?;
        Some(position + usize::from(self.busy()))
    }

    /// `{structure?, full?, job}` with publication headers.
    pub fn read(&self, project_id: &str) -> Value {
        let empty = Project::default();
        let project = self.projects.get(project_id).unwrap_or(&empty);
        let mut reply = json!({"job": self.describe_id(project_id)["job"]});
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

    /// The default tier's publication (PROTOCOL "Default tier"): the newest full
    /// tier if there is one, else the structure tier. A structure tier promoted
    /// before its run's full tier (SF1) is shown only while no full map exists, so a
    /// refresh never trades a map with connections for one without.
    pub fn current(&self, project_id: &str) -> Result<Arc<Publication>, super::store::MethodError> {
        let project = self.projects.get(project_id);
        let structure = project.and_then(|p| p.structure.as_ref());
        let full = project.and_then(|p| p.full.as_ref());
        match (structure, full) {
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

    /// The job object: generation, state, reason, the tier a run is on and, from
    /// P0.8, a run's `elapsed_ms` and `progress` (`{phase, done?, total?}`) and a
    /// waiting project's `ahead`.
    fn describe(project: &Project, ahead: Option<usize>) -> Value {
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
        if let Some(running) = &project.job {
            let tier = if project.structure_ready == Some(running.generation) {
                Tier::Full
            } else {
                Tier::Structure
            };
            job["tier_running"] = json!(tier.as_str());
            job["elapsed_ms"] = json!(running.since.elapsed().as_millis() as u64);
            if let Some(report) = running
                .progress
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .clone()
            {
                job["progress"] = json!(report);
            }
        } else if let Some(ahead) = ahead {
            job["ahead"] = json!(ahead);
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
        project.structure_ready = None;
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
            run_id: crate::ids::Uuid::new_v4().to_string(),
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
            expected: if project.explicit_run {
                None
            } else {
                project.verified.clone()
            },
        };
        match spawn(&input, deadline, Arc::clone(notify)) {
            Ok(job) => {
                // A request that couldn't start stays the user's until one does.
                project.running_explicit = std::mem::take(&mut project.explicit_run);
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
                record_run(
                    data,
                    &target.project_id,
                    run_record(
                        generation,
                        None,
                        "failed",
                        Some("worker_failed"),
                        Some(&error.to_string()),
                        &[],
                        None,
                    ),
                );
                Err(error)
            }
        }
    }

    /// Applies a reader thread's report. A report for a generation that is no
    /// longer running is stale: its files are removed and nothing else changes.
    pub fn complete(&mut self, completion: Completion) {
        let project_id = completion.project_id.clone();
        self.complete_report(completion);
        self.record_owner_names(&project_id);
    }

    /// AC1: writes `owners.json` when the project's current map changed (a
    /// restore, a publication); a failed write is tried again next time.
    fn record_owner_names(&mut self, project_id: &str) {
        let Ok(publication) = self.current(project_id) else {
            return;
        };
        let Some(project) = self.projects.get_mut(project_id) else {
            return;
        };
        if project.forgotten
            || project.owners_written.as_deref() == Some(publication.publication_id.as_str())
        {
            return;
        }
        match write_project_file(&self.data, project_id, OWNERS, &owner_names(&publication)) {
            Ok(()) => project.owners_written = Some(publication.publication_id.clone()),
            Err(error) => diag!("architecture: {project_id}: {OWNERS}: {error:#}"),
        }
    }

    fn complete_report(&mut self, completion: Completion) {
        if let Outcome::RestoreFinished = completion.outcome {
            self.restored = true;
            self.start_next();
            return;
        }
        if let Outcome::Restored(publication) = completion.outcome {
            let project = self
                .projects
                .entry(completion.project_id.clone())
                .or_default();
            if !project.forgotten && !project.restores_stale {
                // P0.13: a restored full map's record of what it was made from.
                if publication.tier == Tier::Full {
                    let record = read_project_file(&self.data, &completion.project_id, VERIFIED)
                        .filter(|r| r["generation"].as_u64() == Some(publication.generation));
                    project.verified = record.and_then(|r| {
                        Some(worker::Expected {
                            stamps_sha256: r["stamps_sha256"].as_str()?.to_owned(),
                            analysis: r["analysis"].as_str()?.to_owned(),
                        })
                    });
                }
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
            // Only staging files: a tier this run published before it stopped
            // (SF1) stays a publication.
            if let Ok(dir) = &dir {
                let _ = files::remove_pending_generation(dir, completion.generation);
            }
            return;
        }
        // SF1: the structure tier is published while the run goes on.
        if let Outcome::StructureReady {
            pending,
            publication,
        } = completion.outcome
        {
            let promoted = dir
                .as_ref()
                .map_err(|e| anyhow::anyhow!("{e}"))
                .and_then(|dir| {
                    files::promote(
                        dir,
                        &pending,
                        &files::file_name(completion.generation, publication.tier),
                    )
                });
            match promoted {
                Ok(()) => {
                    project.structure_ready = Some(completion.generation);
                    project.retain(publication);
                }
                // The run's end promotes it instead, or reports why it can't.
                Err(error) => diag!("architecture structure tier not promoted early: {error}"),
            }
            return;
        }
        let duration = project.job.as_ref().map(|job| job.since.elapsed());
        project.job = None;
        project.finished = Some(Instant::now());
        let structure_done = project.structure_ready == Some(completion.generation);
        // Whether this run's structure tier is a publication whatever its end.
        let mut structure_published = structure_done;
        // Only the current run's verified staging file becomes a publication.
        let outcome = match (completion.outcome, &dir) {
            (
                Outcome::Published {
                    pending,
                    publication,
                    full,
                    cost,
                    stamps,
                },
                Ok(dir),
            ) => {
                let name = files::file_name(completion.generation, publication.tier);
                let promoted = if structure_done {
                    Ok(())
                } else {
                    files::promote(dir, &pending, &name)
                };
                match promoted {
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
                            stamps,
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
            // The structure tier stays published (promoted now if the early
            // promotion didn't happen); the run fails with the full tier's reason.
            (
                Outcome::FullFailed {
                    pending,
                    publication,
                    reason,
                    detail,
                },
                Ok(dir),
            ) => {
                if !structure_done {
                    let name = files::file_name(completion.generation, publication.tier);
                    match files::promote(dir, &pending, &name) {
                        Ok(()) => {
                            structure_published = true;
                            project.retain(publication)
                        }
                        Err(error) => diag!("architecture structure tier not promoted: {error}"),
                    }
                }
                Outcome::Failed { reason, detail }
            }
            (Outcome::FullFailed { reason, detail, .. }, Err(_)) => {
                Outcome::Failed { reason, detail }
            }
            (outcome, _) => outcome,
        };
        // No run of this project is current now, so any staging file is a leftover.
        // A run that stopped after its structure tier left a publication, so the
        // folder is pruned whatever the outcome.
        if let Ok(dir) = &dir {
            let _ = files::sweep_pending(dir);
            let _ = files::prune(dir, KEEP_GENERATIONS);
        }
        // P0.9: the run's record.
        let structure_only: &[&str] = if structure_published {
            &["structure"]
        } else {
            &[]
        };
        let record = match &outcome {
            Outcome::Published { full, cost, .. } => run_record(
                completion.generation,
                duration,
                if full.is_some() {
                    "complete"
                } else {
                    "structure_only"
                },
                None,
                None,
                if full.is_some() {
                    &["structure", "full"]
                } else {
                    &["structure"]
                },
                cost.as_ref().map(|c| c.peak_memory_bytes),
            ),
            Outcome::Unchanged => run_record(
                completion.generation,
                duration,
                "unchanged",
                None,
                None,
                &[],
                None,
            ),
            Outcome::Changing => run_record(
                completion.generation,
                duration,
                "changing",
                Some("repository_changing"),
                None,
                structure_only,
                None,
            ),
            Outcome::Failed { reason, detail } => run_record(
                completion.generation,
                duration,
                "failed",
                Some(reason),
                Some(detail),
                structure_only,
                None,
            ),
            _ => Value::Null,
        };
        if !record.is_null() {
            record_run(&self.data, &completion.project_id, record);
        }
        match outcome {
            Outcome::Published {
                publication,
                full,
                cost,
                stamps,
                ..
            } => {
                project.state = Some(State::Idle);
                project.reason = None;
                project.attempts = 0;
                project.failures = 0;
                project.retain(publication);
                // P0.13: what this map was made from, for the next check. A map a
                // time limit cut (it depends on the machine's load) isn't kept as
                // current: the next run analyzes again.
                let timed = full.as_ref().is_some_and(|(_, full)| {
                    full.coverage
                        .iter()
                        .any(|c| c.notes.iter().any(|n| n.code.ends_with("time_budget")))
                });
                if timed {
                    project.verified = None;
                }
                if let (Some((_, full)), Some(verified), false) = (&full, stamps, timed) {
                    let verified = *verified;
                    let record = json!({
                        "generation": full.generation,
                        "stamps_sha256": verified.stamps_sha256,
                        "analysis": verified.analysis,
                    });
                    let _ =
                        write_project_file(&self.data, &completion.project_id, VERIFIED, &record);
                    project.verified = Some(verified);
                }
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
            }
            Outcome::Unchanged => {
                project.state = Some(State::Idle);
                project.reason = None;
                project.attempts = 0;
                project.failures = 0;
            }
            Outcome::Changing => {
                // The user's run retries as the user's: never `unchanged`.
                project.explicit_run |= project.running_explicit;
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
            Outcome::Restored(_)
            | Outcome::RestoreFinished
            | Outcome::StructureReady { .. }
            | Outcome::FullFailed { .. } => {
                unreachable!("handled above")
            }
        }
        if project.wanted {
            project.wanted = false;
            self.waiting.push_back(completion.project_id);
        }
        self.start_next();
    }

    /// Starts the next waiting project if the worker is free.
    fn start_next(&mut self) {
        while self.restored && !self.busy() {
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
                    let duration = job.since.elapsed();
                    let tiers: &[&str] = if project.structure_ready == Some(generation) {
                        &["structure"]
                    } else {
                        &[]
                    };
                    record_run(
                        &self.data,
                        id,
                        run_record(
                            generation,
                            Some(duration),
                            "failed",
                            Some("timeout"),
                            None,
                            tiers,
                            None,
                        ),
                    );
                    project.job = None; // kills the process group
                    project.finished = Some(Instant::now());
                    project.state = Some(State::Failed);
                    project.reason = Some("timeout");
                    project.failures += 1;
                    // A structure tier the run already published stays (SF1).
                    if let Ok(dir) = publications(&self.data, id) {
                        let _ = files::remove_pending_generation(&dir, generation);
                        let _ = files::prune(&dir, KEEP_GENERATIONS);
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
                p.target.is_some()
                    && p.job.is_none()
                    && !p.wanted
                    && p.retry_at.is_none()
                    && !p.cancelled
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
            // A re-added project maps again from scratch, a cancel included (P0.8).
            project.cancelled = false;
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
        project.verified = None;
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
            let job = &Self::describe(project, self.ahead(id))["job"];
            let mut status = json!({"generation": job["generation"], "state": job["state"]});
            // SF1: the structure tier is promoted mid-run, so the tier a run is on
            // is part of the status; the app reads the map when it changes.
            if !job["tier_running"].is_null() {
                status["tier_running"] = job["tier_running"].clone();
            }
            // P0.8: progress for the status line; the app reads the map only when
            // the fields above change.
            for key in ["elapsed_ms", "progress", "ahead"] {
                if !job[key].is_null() {
                    status[key] = job[key].clone();
                }
            }
            out.insert(id.clone(), status);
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
    let mut child = crate::descriptors::spawn(&mut command)?;
    let mut stdin = child.stdin.take().expect("piped stdin");
    // The input line is written and stdin stays open as the worker's lifeline.
    let written = writeln!(stdin, "{}", serde_json::to_string(input)?).and_then(|()| stdin.flush());
    let stdout = child.stdout.take().expect("piped stdout");
    let mut stderr = child.stderr.take().expect("piped stderr");
    let progress = Arc::new(std::sync::Mutex::new(None));
    let job = Job {
        child,
        lifeline: Some(stdin),
        generation: input.generation,
        since: Instant::now(),
        deadline,
        progress: Arc::clone(&progress),
    };
    written?;
    let project_id = input.project_id.clone();
    let generation = input.generation;
    let pending = files::pending_name(input.generation, &input.run_id);
    let pending_full = files::pending_tier_name(input.generation, &input.run_id, Tier::Full);
    let output_dir = input.output_dir.clone();
    let identity = input.repository_identity.clone();
    // stderr closes only when the worker exits. Its own thread keeps a bounded
    // diagnostic, so stdout's status lines are read as they arrive (SF1).
    let diagnostic = std::thread::Builder::new()
        .name("atlas-architecture-stderr".into())
        .spawn(move || {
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
            diagnostic
        })?;
    std::thread::Builder::new()
        .name("atlas-architecture-job".into())
        .spawn(move || {
            let run = Run {
                generation,
                pending: &pending,
                pending_full: &pending_full,
                project_id: &project_id,
                output_dir: &output_dir,
                identity: &identity,
                progress: &progress,
            };
            let outcome = run.read(std::io::BufReader::new(stdout), diagnostic, &mut |ready| {
                notify(Completion {
                    project_id: project_id.clone(),
                    generation,
                    outcome: ready,
                })
            });
            // Staging files are the control loop's to sweep: it may still be
            // promoting the structure tier reported above.
            notify(Completion {
                project_id: project_id.clone(),
                generation,
                outcome,
            });
        })?;
    Ok(job)
}

/// What one run's reader checks its status lines against.
struct Run<'a> {
    generation: u64,
    pending: &'a str,
    pending_full: &'a str,
    project_id: &'a str,
    output_dir: &'a Path,
    identity: &'a Repository,
    progress: &'a std::sync::Mutex<Option<super::progress::Report>>,
}

/// The structure status line, checked, kept for the full tier's line.
struct StructureLine {
    output: String,
    publication: Arc<Publication>,
    head: String,
    index_sha256: String,
    stamps_sha256: Option<String>,
    analysis: Option<String>,
}

fn failed(reason: &'static str, detail: impl Into<String>) -> Outcome {
    Outcome::Failed {
        reason,
        detail: detail.into(),
    }
}

impl Run<'_> {
    /// Reads the status lines as the worker prints them, at most `STATUS_LIMIT`
    /// bytes in all. The structure line is checked when it arrives and, if the
    /// repository is still what the worker captured, reported through `ready`;
    /// the run's outcome is returned once stdout ends.
    fn read(
        &self,
        mut stdout: impl std::io::BufRead,
        diagnostic: std::thread::JoinHandle<Vec<u8>>,
        ready: &mut dyn FnMut(Outcome),
    ) -> Outcome {
        let mut lines: Vec<Vec<u8>> = Vec::new();
        let mut used = 0usize;
        let mut structure: Option<Result<StructureLine, Outcome>> = None;
        // Whether the repository still matched when the structure line arrived.
        let mut structure_current: Option<Result<bool, String>> = None;
        loop {
            // Each line is read whole up to the status budget, so a progress line
            // (P0.8) never splits; only status lines spend the budget.
            let mut line = Vec::new();
            let n = match (&mut stdout)
                .take(worker::STATUS_LIMIT as u64 + 1)
                .read_until(b'\n', &mut line)
            {
                Err(error) => return failed("worker_failed", error.to_string()),
                Ok(0) => break,
                Ok(n) => n,
            };
            if line.last() == Some(&b'\n') {
                line.pop();
            }
            match super::progress::parse(&line) {
                Some(Ok(report)) => {
                    *self
                        .progress
                        .lock()
                        .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(report);
                    continue;
                }
                Some(Err(why)) => return failed("invalid_output", why),
                None => {}
            }
            used += n;
            if used > worker::STATUS_LIMIT {
                return failed("invalid_output", "status output exceeds 16 KiB");
            }
            if line.is_empty() {
                continue;
            }
            lines.push(line);
            if lines.len() == 1 {
                let checked = self.structure(&lines[0]);
                if let Ok(s) = &checked {
                    let still = self.unchanged(&s.head, &s.index_sha256);
                    if still == Ok(true) {
                        ready(Outcome::StructureReady {
                            pending: s.output.clone(),
                            publication: s.publication.clone(),
                        });
                    }
                    structure_current = Some(still);
                }
                structure = Some(checked);
            }
        }
        let diagnostic = diagnostic.join().unwrap_or_default();
        // A worker that printed both lines finished; what it wrote to stderr (an
        // adapter's caught panic, P0.5) is logged here, since no failure below
        // carries it.
        if lines.len() == 2 && !diagnostic.is_empty() {
            diag!(
                "architecture analysis of project {}: {}",
                self.project_id,
                String::from_utf8_lossy(&diagnostic).trim_end()
            );
        }
        match lines.len() {
            0 => {
                return failed(
                    "worker_failed",
                    format!(
                        "worker ended without a status line: {}",
                        String::from_utf8_lossy(&diagnostic)
                    ),
                )
            }
            1 | 2 => {}
            _ => {
                return failed(
                    "invalid_output",
                    "worker printed more than two status lines",
                )
            }
        }
        let structure = match structure.expect("a first line was read") {
            Ok(structure) => structure,
            // Changing and too many files are only answers on their own.
            Err(outcome) if lines.len() == 1 => return outcome,
            Err(Outcome::Failed { reason, detail }) => return failed(reason, detail),
            Err(_) => return failed("invalid_output", "unknown status"),
        };
        match structure_current.expect("checked with the structure line") {
            Ok(true) => {}
            Ok(false) => return Outcome::Changing,
            Err(error) => return failed("worker_failed", error),
        }
        // A worker that succeeds always prints the full line, so ending after the
        // structure line means the full tier failed (a crash, an invalid full
        // publication, a full disk). The structure tier is kept; the run fails.
        let Some(full_line) = lines.get(1) else {
            return Outcome::FullFailed {
                pending: structure.output,
                publication: structure.publication,
                reason: "worker_failed",
                detail: format!(
                    "the worker stopped after the structure tier: {}",
                    String::from_utf8_lossy(&diagnostic)
                ),
            };
        };
        let (full, cost) = match self.full(full_line, &structure) {
            Ok(full) => full,
            Err(Outcome::Failed { reason, detail }) => {
                return Outcome::FullFailed {
                    pending: structure.output,
                    publication: structure.publication,
                    reason,
                    detail,
                }
            }
            Err(outcome) => return outcome,
        };
        // The repository must still be what the worker captured.
        match self.unchanged(&structure.head, &structure.index_sha256) {
            Ok(true) => Outcome::Published {
                pending: structure.output,
                publication: structure.publication,
                full: Some(full),
                cost,
                stamps: structure.stamps_sha256.zip(structure.analysis).map(
                    |(stamps_sha256, analysis)| {
                        Box::new(worker::Expected {
                            stamps_sha256,
                            analysis,
                        })
                    },
                ),
            },
            Ok(false) => Outcome::Changing,
            Err(error) => failed("worker_failed", error),
        }
    }

    /// Checks the structure status line and the file it names.
    fn structure(&self, line: &[u8]) -> Result<StructureLine, Outcome> {
        let Ok(status) = serde_json::from_slice::<Status>(line) else {
            return Err(failed("invalid_output", "malformed status line"));
        };
        if status.tier != Tier::Structure.as_str() {
            return Err(failed("invalid_output", "unexpected tier in status line"));
        }
        match status.status.as_str() {
            "repository_changing" => return Err(Outcome::Changing),
            "unchanged" => return Err(Outcome::Unchanged),
            "too_many_files" => {
                return Err(failed(
                    "too_many_files",
                    "the repository lists more files than the analysis admits",
                ))
            }
            "ok" => {}
            _ => return Err(failed("invalid_output", "unknown status")),
        }
        let (Some(output), Some(sha256), Some(head), Some(index_sha256)) = (
            status.output,
            status.sha256,
            status.head,
            status.index_sha256,
        ) else {
            return Err(failed("invalid_output", "incomplete status line"));
        };
        if output != self.pending {
            return Err(failed("invalid_output", "status names an unexpected file"));
        }
        let dir = files::private_directory(self.output_dir)
            .map_err(|error| failed("worker_failed", error.to_string()))?;
        let (publication, checksum) = files::read(&dir, &output)
            .map_err(|error| failed("invalid_output", error.to_string()))?;
        if checksum != sha256
            || publication.generation != self.generation
            || publication.project_id != self.project_id
            || publication.tier != Tier::Structure
        {
            return Err(failed(
                "invalid_output",
                "publication does not match its status line",
            ));
        }
        Ok(StructureLine {
            output,
            publication: Arc::new(publication),
            head,
            index_sha256,
            stamps_sha256: status.stamps_sha256,
            analysis: status.analysis,
        })
    }

    /// Checks the full tier's status line: the same capture as the structure tier.
    #[allow(clippy::type_complexity)]
    fn full(
        &self,
        line: &[u8],
        structure: &StructureLine,
    ) -> Result<((String, Arc<Publication>), Option<worker::RunCost>), Outcome> {
        let Ok(full) = serde_json::from_slice::<Status>(line) else {
            return Err(failed("invalid_output", "malformed full status line"));
        };
        let same_capture = full.tier == Tier::Full.as_str()
            && full.status == "ok"
            && full.output.as_deref() == Some(self.pending_full)
            && full.head.as_ref() == Some(&structure.head)
            && full.index_sha256.as_ref() == Some(&structure.index_sha256);
        let cost = full.run;
        let Some(full_sha256) = full.sha256.filter(|_| same_capture) else {
            return Err(failed(
                "invalid_output",
                "full status line does not match the run",
            ));
        };
        let dir = files::private_directory(self.output_dir)
            .map_err(|error| failed("worker_failed", error.to_string()))?;
        let (publication, checksum) = files::read(&dir, self.pending_full)
            .map_err(|error| failed("invalid_output", error.to_string()))?;
        if checksum != full_sha256
            || publication.generation != self.generation
            || publication.project_id != self.project_id
            || publication.tier != Tier::Full
            || publication.input_fingerprint != structure.publication.input_fingerprint
        {
            return Err(failed(
                "invalid_output",
                "full publication does not match its status line",
            ));
        }
        Ok(((self.pending_full.to_owned(), Arc::new(publication)), cost))
    }

    /// Whether HEAD and the index are still what the worker captured.
    fn unchanged(&self, head: &str, index_sha256: &str) -> Result<bool, String> {
        let deadline = Instant::now() + Duration::from_secs(10);
        let current = (|| -> Result<(String, String)> {
            self.identity.validate_until(deadline)?;
            let git =
                super::inventory::reader(self.identity.root(), self.identity.common(), deadline)?;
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
            Ok((now_head, now_index)) => Ok(now_head == head && now_index == index_sha256),
            Err(error) => Err(error.to_string()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn run_records_keep_the_newest_and_never_the_home_folder() {
        let temp = tempfile::tempdir().unwrap();
        let data = temp.path();
        let project = "11111111-2222-4333-8444-555555555555";
        assert!(
            runs(data, project).is_empty(),
            "no folder, no records, none created"
        );
        assert!(!project_directory(data, project).exists());
        for generation in 1..=60 {
            record_run(
                data,
                project,
                run_record(
                    generation,
                    None,
                    "complete",
                    None,
                    None,
                    &["structure", "full"],
                    None,
                ),
            );
        }
        let kept = runs(data, project);
        assert_eq!(kept.len(), RUNS_KEPT);
        assert_eq!(kept[0]["generation"], 60, "newest first");
        assert_eq!(kept[RUNS_KEPT - 1]["generation"], 11);
        // A damaged line is dropped; the rest stays.
        let dir = files::private_directory(&project_directory(data, project)).unwrap();
        let mut body = files::read_plain(&dir, RUNS, RUNS_BYTES).unwrap();
        body.extend_from_slice(b"{not json\n");
        files::write_plain(&dir, RUNS, &body).unwrap();
        let home = std::env::var("HOME").unwrap();
        let detail = format!(
            "publication {home}/Library/x.json fails its checksum {}",
            "é".repeat(400)
        );
        record_run(
            data,
            project,
            run_record(
                61,
                Some(Duration::from_millis(1500)),
                "failed",
                Some("worker_failed"),
                Some(&detail),
                &[],
                None,
            ),
        );
        let kept = runs(data, project);
        assert_eq!(kept.len(), RUNS_KEPT);
        let last = &kept[0];
        assert_eq!(
            (last["outcome"].as_str(), last["reason"].as_str()),
            (Some("failed"), Some("worker_failed"))
        );
        assert_eq!(last["duration_ms"], 1500);
        let text = last["detail"].as_str().unwrap();
        assert!(
            text.starts_with("publication ~/Library/x.json") && !text.contains(&home),
            "{text}"
        );
        assert_eq!(
            text.chars().count(),
            DETAIL_CHARS + 1,
            "clipped, with an ellipsis"
        );
        // P0.13: unchanged runs coalesce into one counted record.
        for _ in 0..3 {
            record_run(
                data,
                project,
                run_record(62, None, "unchanged", None, None, &[], None),
            );
        }
        let kept = runs(data, project);
        assert_eq!(
            (kept[0]["outcome"].as_str(), kept[0]["count"].as_u64()),
            (Some("unchanged"), Some(3))
        );
        assert_eq!(kept[1]["generation"], 61, "the record before them stays");
        assert_eq!(
            home_redacted("a /Users/ann/b /Users/anne '/Users/ann'", "/Users/ann"),
            "a ~/b /Users/anne '~'"
        );
    }
}
