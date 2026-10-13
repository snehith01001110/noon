//! Runtime ownership of analysis workers (SM04). Each run is a child process in
//! its own process group, spawned like `workspace-create`. The owning `Job` kills
//! the group when dropped, and the control loop enforces the deadline. A reader
//! thread verifies the output off the control loop (checksum, full validation, and
//! HEAD and index re-check) and reports a `Completion`. Runs never use the
//! inspection lane, and every run, including a retry, gets a new generation.

use super::files;
use super::model::Tier;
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

pub const DEFAULT_DEADLINE: Duration = Duration::from_secs(120);
const MAX_ATTEMPTS: u32 = 3;
const RETRY_DELAY: Duration = Duration::from_millis(250);
const KEEP_GENERATIONS: usize = 2;

/// How a run ended, as observed by its reader thread.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// Verified under its staging name; the control loop promotes it if still current.
    Published {
        pending: String,
        publication_id: String,
        sha256: String,
    },
    Changing,
    Failed {
        reason: &'static str,
        detail: String,
    },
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

struct Project {
    target: Target,
    job: Option<Job>,
    next_generation: u64,
    state: State,
    reason: Option<&'static str>,
    attempts: u32,
    retry_at: Option<Instant>,
    queued: bool,
    /// Generation and publication ID of the last verified publication.
    published: Option<(u64, String)>,
}

type Notify = Arc<dyn Fn(Completion) + Send + Sync>;

pub struct Jobs {
    data: PathBuf,
    projects: BTreeMap<String, Project>,
    notify: Notify,
}

pub fn project_directory(data: &Path, project_id: &str) -> PathBuf {
    data.join("architecture-v1").join(project_id)
}

impl Jobs {
    pub fn new(data: &Path, notify: impl Fn(Completion) + Send + Sync + 'static) -> Self {
        Self {
            data: data.to_path_buf(),
            projects: BTreeMap::new(),
            notify: Arc::new(notify),
        }
    }

    fn deadline() -> Duration {
        #[cfg(debug_assertions)]
        if let Some(ms) = std::env::var("ATLAS_ARCHITECTURE_DEADLINE_MS")
            .ok()
            .and_then(|v| v.parse::<u64>().ok())
        {
            return Duration::from_millis(ms.max(100));
        }
        DEFAULT_DEADLINE
    }

    /// Starts a run, or marks one queued behind the running one.
    pub fn refresh(&mut self, target: Target) -> Result<Value> {
        if !super::text::is_uuid(&target.project_id) {
            bail!("invalid project ID");
        }
        if !self.projects.contains_key(&target.project_id) {
            let dir = files::private_directory(
                &project_directory(&self.data, &target.project_id).join("publications"),
            )?;
            // Nothing of this runtime runs for the project yet, so staging files are
            // leftovers of a previous runtime; they are never promoted.
            files::sweep_pending(&dir)?;
            let next_generation = files::latest_generation(&dir)?.unwrap_or(0) + 1;
            self.projects.insert(
                target.project_id.clone(),
                Project {
                    target: target.clone(),
                    job: None,
                    next_generation,
                    state: State::Idle,
                    reason: None,
                    attempts: 0,
                    retry_at: None,
                    queued: false,
                    published: None,
                },
            );
        }
        let project = self
            .projects
            .get_mut(&target.project_id)
            .expect("inserted above");
        project.target = target;
        if project.job.is_some() || project.retry_at.is_some() {
            project.queued = true;
        } else {
            project.attempts = 0;
            Self::start(&self.data, &self.notify, project)?;
        }
        Ok(Self::describe(project))
    }

    fn describe(project: &Project) -> Value {
        let generation = project
            .job
            .as_ref()
            .map(|job| job.generation)
            .unwrap_or(project.next_generation.saturating_sub(1));
        let state = if project.queued && project.state == State::Running {
            State::Queued
        } else {
            project.state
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
        let generation = project.next_generation;
        project.next_generation += 1;
        project.retry_at = None;
        let directory = project_directory(data, &project.target.project_id);
        let deadline = Self::deadline();
        let input = worker::Input {
            project_id: project.target.project_id.clone(),
            generation,
            run_id: uuid::Uuid::new_v4().to_string(),
            name: project.target.name.clone(),
            repository_identity: project.target.identity.clone(),
            profile: ProfileInput {
                id: worker::DEFAULT_PROFILE.0.into(),
                version: worker::DEFAULT_PROFILE.1,
            },
            output_dir: directory.join("publications"),
            cache_dir: directory.join("cache"),
            deadline_ms: deadline.as_millis() as u64,
        };
        match spawn(&input, deadline, Arc::clone(notify)) {
            Ok(job) => {
                project.job = Some(job);
                project.state = State::Running;
                project.reason = None;
                Ok(())
            }
            Err(error) => {
                project.state = State::Failed;
                project.reason = Some("worker_failed");
                Err(error)
            }
        }
    }

    /// Applies a reader thread's report. Reports for a generation that is no
    /// longer running are stale: their files are removed and nothing else changes.
    pub fn complete(&mut self, completion: Completion) {
        let Some(project) = self.projects.get_mut(&completion.project_id) else {
            return;
        };
        let current = project
            .job
            .as_ref()
            .is_some_and(|job| job.generation == completion.generation);
        let dir = files::private_directory(
            &project_directory(&self.data, &completion.project_id).join("publications"),
        );
        if !current {
            if let Ok(dir) = &dir {
                let _ = files::remove_generation(dir, completion.generation);
            }
            return;
        }
        project.job = None;
        // Only the current run's verified staging file becomes a publication.
        let outcome = match (completion.outcome, &dir) {
            (
                Outcome::Published {
                    pending,
                    publication_id,
                    sha256,
                },
                Ok(dir),
            ) => {
                let name = files::file_name(completion.generation, Tier::Structure);
                match files::promote(dir, &pending, &name) {
                    Ok(()) => Outcome::Published {
                        pending,
                        publication_id,
                        sha256,
                    },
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
            Outcome::Published { publication_id, .. } => {
                project.state = State::Idle;
                project.reason = None;
                project.attempts = 0;
                project.published = Some((completion.generation, publication_id));
                if let Ok(dir) = &dir {
                    let _ = files::prune(dir, KEEP_GENERATIONS);
                }
            }
            Outcome::Changing => {
                project.attempts += 1;
                if project.attempts < MAX_ATTEMPTS {
                    project.state = State::Retrying;
                    project.reason = Some("repository_changing");
                    project.retry_at = Some(Instant::now() + RETRY_DELAY);
                    return;
                }
                project.state = State::Failed;
                project.reason = Some("repository_changing");
            }
            Outcome::Failed { reason, .. } => {
                project.state = State::Failed;
                project.reason = Some(reason);
            }
        }
        self.start_queued(&completion.project_id);
    }

    fn start_queued(&mut self, project_id: &str) {
        let Some(project) = self.projects.get_mut(project_id) else {
            return;
        };
        if project.queued && project.job.is_none() {
            project.queued = false;
            project.attempts = 0;
            let _ = Self::start(&self.data, &self.notify, project);
        }
    }

    /// Enforces deadlines and starts due retries. Call from the control loop.
    pub fn tick(&mut self) {
        let ids: Vec<String> = self.projects.keys().cloned().collect();
        for id in ids {
            let project = self.projects.get_mut(&id).expect("listed above");
            if let Some(job) = &project.job {
                if job.since.elapsed() > job.deadline {
                    let generation = job.generation;
                    project.job = None; // kills the process group
                    project.state = State::Failed;
                    project.reason = Some("timeout");
                    if let Ok(dir) = files::private_directory(
                        &project_directory(&self.data, &id).join("publications"),
                    ) {
                        let _ = files::remove_generation(&dir, generation);
                    }
                    self.start_queued(&id);
                    continue;
                }
            }
            if project.retry_at.is_some_and(|at| Instant::now() >= at) {
                let _ = Self::start(&self.data, &self.notify, project);
            }
        }
    }

    /// Kills every worker. Called on runtime shutdown.
    pub fn shutdown(&mut self) {
        for project in self.projects.values_mut() {
            project.job = None;
            project.retry_at = None;
            project.queued = false;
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
                    &pending,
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
                if let Ok(dir) = files::private_directory(&output_dir) {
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
    pending: &str,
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
    let [line] = lines.as_slice() else {
        let detail = if lines.is_empty() {
            format!(
                "worker ended without a status line: {}",
                String::from_utf8_lossy(diagnostic)
            )
        } else {
            "worker printed more than one status line".into()
        };
        return failed(
            if lines.is_empty() {
                "worker_failed"
            } else {
                "invalid_output"
            },
            detail,
        );
    };
    let Ok(status) = serde_json::from_slice::<Status>(line) else {
        return failed("invalid_output", "malformed status line".into());
    };
    if status.tier != Tier::Structure.as_str() {
        return failed("invalid_output", "unexpected tier in status line".into());
    }
    match status.status.as_str() {
        "repository_changing" => return Outcome::Changing,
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
        let stage = git.bytes(&[
            "-c",
            "core.excludesFile=/dev/null",
            "ls-files",
            "--stage",
            "-z",
        ])?;
        Ok((
            head,
            format!("{:x}", <sha2::Sha256 as sha2::Digest>::digest(&stage)),
        ))
    })();
    match current {
        Ok((now_head, now_index)) if now_head == head && now_index == index_sha256 => {
            Outcome::Published {
                pending: output,
                publication_id: publication.publication_id,
                sha256,
            }
        }
        Ok(_) => Outcome::Changing,
        Err(error) => failed("worker_failed", error.to_string()),
    }
}
