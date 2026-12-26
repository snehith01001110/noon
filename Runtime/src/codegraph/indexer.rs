//! LM2: the runtime's side of the indexer child (`index_main`). It starts the
//! child on the first base it wants and wants one for each project's newest
//! full map (`follow`, fed from `Jobs::bases`). It pauses base work while a map
//! runs (`tick`), and has a project's code graph forgotten when the project is
//! removed. When the child exits it starts another and sends the unfinished
//! work again: a recycle (to give back memory) always, a crash at most three
//! times in ten minutes. Its state rides on `activity.read` as `codegraph`.
//!
//! The child runs in its own process group with the runtime's clean Git
//! environment; its input is its lifeline, and dropping the indexer kills it.

use super::base::Request;
use crate::coordination::triggers::Finished;
use anyhow::{Context, Result};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, VecDeque};
use std::io::{BufRead, Write};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// A line from the child of `epoch`, or its output's end (`None`).
pub struct Event {
    epoch: u64,
    line: Option<Value>,
}

type Notify = Arc<dyn Fn(Event) + Send + Sync>;

/// Crashes the indexer survives in `CRASH_WINDOW`; one more and it stops.
const MAX_RESPAWNS: usize = 3;
/// Times a base is asked for again when Git ran out of its time (a busy Mac):
/// nothing else would before the project's next map.
const SLOW_GIT_RETRIES: u32 = 3;
const CRASH_WINDOW: Duration = Duration::from_secs(600);
/// The longest reason kept from the child.
const MAX_REASON: usize = 300;
/// SK2a: a delta this long after its first change is logged as slow...
const SLOW: Duration = Duration::from_secs(5);
/// ...at most once a project in this long.
const SLOW_EVERY: Duration = Duration::from_secs(30);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum State {
    Queued,
    Building,
    Complete,
    Failed,
}

impl State {
    fn as_str(self) -> &'static str {
        match self {
            Self::Queued => "queued",
            Self::Building => "building",
            Self::Complete => "complete",
            Self::Failed => "failed",
        }
    }
}

struct Tracked {
    wanted: Request,
    /// The child (by epoch) that has this request.
    sent: Option<u64>,
    state: State,
    files_done: u64,
    files_total: u64,
    /// PL26: the build is an update beside the index still served.
    updating: bool,
    /// Files the last finished build read (the rest were unchanged).
    files_read: Option<u64>,
    reason: Option<String>,
    /// LM10a review: its base's symbol pass hasn't said `symbols_done`; sent
    /// again to a new child (`sent` names the one that has it).
    symbols_pending: bool,
    /// Times this base was asked for again because Git ran out of its time.
    slow_git: u32,
}

struct Running {
    child: Child,
    stdin: Option<ChildStdin>,
    epoch: u64,
    /// It said it exits to give back memory: not a crash.
    recycling: bool,
}

impl Drop for Running {
    fn drop(&mut self) {
        unsafe {
            libc::kill(-(self.child.id() as i32), libc::SIGKILL);
        }
        self.stdin.take();
        let until = Instant::now() + Duration::from_secs(3);
        while matches!(self.child.try_wait(), Ok(None)) && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(5));
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

pub struct Indexer {
    /// RB3 (LM5b review): each task's edge notes last logged (code, message),
    /// so a note that holds delta after delta is logged once.
    notes_logged: BTreeMap<String, Vec<(String, String)>>,
    /// OG6: each task's last failure logged, so one that repeats base after
    /// base (a folder Noon can't open) is logged once while it holds.
    failures_logged: BTreeMap<String, String>,
    data: PathBuf,
    notify: Notify,
    running: Option<Running>,
    epoch: u64,
    projects: BTreeMap<String, Tracked>,
    /// What the current child was told.
    paused: bool,
    crashes: VecDeque<Instant>,
    /// Past its respawns: no child until the runtime starts again.
    stopped: bool,
    /// LM4: deltas sent and not yet done (session to project), those done or
    /// lost since the server last looked, projects whose base finished, and
    /// deltas done per project.
    in_flight: BTreeMap<String, String>,
    /// SK2a: when each in-flight delta was sent, and per project the slow
    /// ones not logged yet and when one last was.
    sent: BTreeMap<String, Instant>,
    slow: BTreeMap<String, (usize, Option<Instant>)>,
    /// Drops not yet confirmed (session to project).
    drops: BTreeMap<String, String>,
    finished: Vec<(String, Finished)>,
    rebased: Vec<String>,
    deltas: BTreeMap<String, u64>,
    /// LM5a: per project, the deltas that changed an overlay.
    overlays: BTreeMap<String, u64>,
    /// CO1: what each project's live tasks share (pairs, warnings), as the
    /// child last counted.
    coordination: BTreeMap<String, (u64, u64)>,
}

impl Indexer {
    pub fn new(data: &Path, notify: impl Fn(Event) + Send + Sync + 'static) -> Self {
        Indexer {
            data: data.to_path_buf(),
            notify: Arc::new(notify),
            running: None,
            epoch: 0,
            projects: BTreeMap::new(),
            paused: false,
            crashes: VecDeque::new(),
            stopped: false,
            in_flight: BTreeMap::new(),
            sent: BTreeMap::new(),
            slow: BTreeMap::new(),
            drops: BTreeMap::new(),
            finished: Vec::new(),
            rebased: Vec::new(),
            deltas: BTreeMap::new(),
            overlays: BTreeMap::new(),
            coordination: BTreeMap::new(),
            notes_logged: BTreeMap::new(),
            failures_logged: BTreeMap::new(),
        }
    }

    /// Wants a base for each project's newest full map; one the indexer
    /// already wants (or has built) stays as it is.
    pub fn follow(&mut self, requests: Vec<Request>) {
        for request in requests {
            if self
                .projects
                .get(&request.project)
                .is_some_and(|t| t.wanted == request)
            {
                continue;
            }
            let state = if self.stopped {
                State::Failed
            } else {
                State::Queued
            };
            // PL26: a project whose last complete index another extractor made is
            // updated beside it; said while it waits its turn too, so its tiles show.
            let updating = !self.stopped && super::base::updating(&self.data, &request.project);
            self.projects.insert(
                request.project.clone(),
                Tracked {
                    wanted: request,
                    sent: None,
                    state,
                    files_done: 0,
                    files_total: 0,
                    updating,
                    files_read: None,
                    reason: self.stopped.then(|| "indexer_stopped".to_owned()),
                    symbols_pending: false,
                    slow_git: 0,
                },
            );
        }
    }

    /// Starts the child when there is work, tells it to pause while `busy`
    /// (a map runs) and sends what it doesn't have yet.
    pub fn tick(&mut self, busy: bool) {
        let work = self
            .projects
            .values()
            .any(|t| matches!(t.state, State::Queued | State::Building) || t.symbols_pending)
            || !self.drops.is_empty();
        if self.running.is_none() && work && !self.stopped {
            if let Err(error) = self.spawn() {
                diag!("codegraph: the indexer didn't start: {error:#}");
                self.crashed();
                return;
            }
        }
        let Some(epoch) = self.running.as_ref().map(|r| r.epoch) else {
            return;
        };
        if self.paused != busy {
            self.paused = busy;
            self.send(json!({"op": if busy { "pause" } else { "resume" }}));
        }
        let unsent: Vec<Request> = self
            .projects
            .values_mut()
            .filter(|t| matches!(t.state, State::Queued | State::Building) && t.sent != Some(epoch))
            .map(|t| {
                t.sent = Some(epoch);
                t.wanted.clone()
            })
            .collect();
        for request in unsent {
            let mut op = serde_json::to_value(&request).expect("a request is JSON");
            op["op"] = json!("base");
            self.send(op);
        }
        // LM10a review: a symbol pass a recycled or crashed child didn't finish.
        let symbols: Vec<Request> = self
            .projects
            .values_mut()
            .filter(|t| t.state == State::Complete && t.symbols_pending && t.sent != Some(epoch))
            .map(|t| {
                t.sent = Some(epoch);
                t.wanted.clone()
            })
            .collect();
        for request in symbols {
            let mut op = serde_json::to_value(&request).expect("a request is JSON");
            op["op"] = json!("symbols");
            self.send(op);
        }
    }

    pub fn event(&mut self, event: Event) {
        if event.epoch != self.epoch {
            return;
        }
        let Some(line) = event.line else {
            // The child is gone: reaped here, its work sent to the next one.
            // Its deltas in flight are lost: their tasks are listed again.
            self.sent.clear();
            for (session, _) in std::mem::take(&mut self.in_flight) {
                self.finished.push((session, Finished::Lost));
            }
            let recycled = self.running.take().is_some_and(|r| r.recycling);
            if !recycled {
                self.crashed();
            }
            return;
        };
        let project = line["project"].as_str().unwrap_or_default();
        let generation = line["generation"].as_u64();
        let current = |t: &&mut Tracked| Some(t.wanted.generation) == generation;
        match line["event"].as_str() {
            Some("base_progress") => {
                if let Some(t) = self.projects.get_mut(project).filter(current) {
                    t.state = State::Building;
                    t.files_done = line["files_done"].as_u64().unwrap_or(0);
                    t.files_total = line["files_total"].as_u64().unwrap_or(0);
                    t.updating = line["updating"].as_bool().unwrap_or(false);
                }
            }
            Some("dropped") => {
                self.drops
                    .remove(line["session"].as_str().unwrap_or_default());
                // Its held notes go with it (RB3 review).
                self.notes_logged
                    .remove(line["session"].as_str().unwrap_or_default());
                self.failures_logged
                    .remove(line["session"].as_str().unwrap_or_default());
                // A task's overlay gone is a change too (LM9a review): readers of
                // `project.map.live` stop showing it.
                *self.overlays.entry(project.to_owned()).or_default() += 1;
                self.adopt_coordination(project, &line["coordination"]);
            }
            Some("delta_done") => {
                let session = line["session"].as_str().unwrap_or_default();
                if let Some(reason) = line["listing_failed"].as_str() {
                    let reason: String = reason.chars().take(MAX_REASON).collect();
                    diag!("codegraph: {project}: task {session}'s worktree couldn't be listed: {reason}");
                }
                if let Some(reason) = line["unread_reason"].as_str() {
                    // LM5a review: these paths kept their rows; the others counted.
                    let count = line["unread"].as_u64().unwrap_or(0);
                    let reason: String = reason.chars().take(MAX_REASON).collect();
                    diag!("codegraph: {project}: task {session}: {count} changed paths couldn't be read: {reason}");
                }
                // LM5b: what limited the changed files' edges, when it changed.
                if line.get("edge_notes").is_some() {
                    let notes: Vec<(String, String)> = line["edge_notes"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .map(|note| {
                            let code = note["code"].as_str().unwrap_or_default().to_owned();
                            let message: String = note["message"]
                                .as_str()
                                .unwrap_or_default()
                                .chars()
                                .take(MAX_REASON)
                                .collect();
                            (code, message)
                        })
                        .collect();
                    let before = self.notes_logged.get(session);
                    // By code and message (RB3 review: one code serves every
                    // language's deferral or panic).
                    for (code, message) in &notes {
                        let logged = before
                            .is_some_and(|b| b.iter().any(|(c, m)| c == code && m == message));
                        if !logged {
                            diag!(
                                "codegraph: {project}: task {session}'s edges: {code}: {message}"
                            );
                        }
                    }
                    if notes.is_empty() {
                        self.notes_logged.remove(session);
                    } else {
                        self.notes_logged.insert(session.to_owned(), notes);
                    }
                }
                if let Some(reason) = line["failed"].as_str() {
                    // Answered: its task isn't listed again in a loop; logged once
                    // while the same reason holds (OG6).
                    let reason: String = reason.chars().take(MAX_REASON).collect();
                    if self.failures_logged.get(session) != Some(&reason) {
                        diag!(
                            "codegraph: {project}: task {session}'s changes weren't indexed: {reason}"
                        );
                        self.failures_logged.insert(session.to_owned(), reason);
                    }
                } else {
                    self.failures_logged.remove(session);
                }
                if self.in_flight.remove(session).is_some() {
                    // SK2a review: a listing that failed is tried again, as is one whose new
                    // files Git couldn't check or that has unread paths (MP4 review: the task
                    // is told as incomplete until one works); and, once, what an earlier runtime left
                    // incomplete (a delta that only tells whether the task runs).
                    let told = line["relist"] == false && line["paths"] == 0;
                    let finished = if line["listing_failed"].is_string()
                        || line["unchecked"] == true
                        || line["unread"].as_u64().unwrap_or(0) > 0
                        || (told && line["tracking_limited"] == true)
                    {
                        Finished::Unlisted
                    } else {
                        Finished::Done
                    };
                    self.finished.push((session.to_owned(), finished));
                    *self.deltas.entry(project.to_owned()).or_default() += 1;
                }
                self.log_slow(project, session, &line);
                // LM5a: an overlay that changed moves its project's `overlays`.
                if line["changed"].as_bool() == Some(true) {
                    *self.overlays.entry(project.to_owned()).or_default() += 1;
                }
                self.adopt_coordination(project, &line["coordination"]);
            }
            Some("retained") => {
                // RB1: orphaned overlays gone; readers of `project.map.live` read again.
                let dropped = line["dropped"].as_array().map_or(0, Vec::len);
                if dropped > 0 {
                    *self.overlays.entry(project.to_owned()).or_default() += dropped as u64;
                    diag!("codegraph: {project}: {dropped} overlays of tasks Noon no longer has were dropped");
                }
                if let Some(error) = line["error"].as_str() {
                    diag!("codegraph: {project}: an orphaned overlay couldn't be dropped: {error}");
                }
                self.adopt_coordination(project, &line["coordination"]);
            }
            Some("base_done") => {
                self.rebased.push(project.to_owned());
                // RB1: the counts against the new base.
                self.adopt_coordination(project, &line["coordination"]);
                if let Some(t) = self.projects.get_mut(project).filter(current) {
                    t.state = State::Complete;
                    t.files_total = line["files"].as_u64().unwrap_or(0);
                    t.files_done = t.files_total;
                    t.files_read = line["read"].as_u64();
                    t.reason = None;
                    t.symbols_pending = line["symbols"] == "pending";
                }
            }
            Some("symbols_done") => {
                if let Some(error) = line["error"].as_str() {
                    let error: String = error.chars().take(MAX_REASON).collect();
                    diag!("codegraph: {project}: the symbols couldn't be made: {error}");
                }
                if let Some(t) = self.projects.get_mut(project).filter(current) {
                    t.symbols_pending = false;
                }
            }
            Some("error") => {
                let message = line["message"].as_str().unwrap_or("error");
                let message: String = message.chars().take(MAX_REASON).collect();
                diag!("codegraph: {project}: {message}");
                if let Some(t) = self.projects.get_mut(project).filter(current) {
                    if message.contains(crate::review_retry::TIMED_OUT)
                        && t.slow_git < SLOW_GIT_RETRIES
                    {
                        t.slow_git += 1;
                        t.state = State::Queued;
                        t.sent = None; // the next tick sends it, behind the others
                    } else {
                        t.state = State::Failed;
                        t.reason = Some(message);
                    }
                }
            }
            Some("recycle") => {
                if let Some(running) = &mut self.running {
                    running.recycling = true;
                }
            }
            _ => {}
        }
    }

    /// The project was removed: its work is dropped and its code graph closed
    /// and deleted (the project folder goes with `Jobs::forget` too).
    /// LM4: sends a task's delta (starting the child if needed); its end
    /// comes back from `take_finished`, delivered or lost with the child.
    pub fn delta(&mut self, delta: &crate::coordination::triggers::Delta) {
        if self.stopped {
            self.finished.push((delta.session.clone(), Finished::Lost));
            return;
        }
        if self.running.is_none() {
            if let Err(error) = self.spawn() {
                diag!("codegraph: the indexer didn't start: {error:#}");
                self.crashed();
                self.finished.push((delta.session.clone(), Finished::Lost));
                return;
            }
        }
        let paths: Vec<String> = delta
            .paths
            .iter()
            .map(|p| base64::Engine::encode(&base64::engine::general_purpose::STANDARD, p))
            .collect();
        self.send(
            json!({"op": "delta", "project": delta.project, "session": delta.session,
                         "worktree": delta.worktree, "paths": paths, "relist": delta.relist, "live": delta.live,
                         "observed_at": delta.observed_at}),
        );
        self.in_flight
            .insert(delta.session.clone(), delta.project.clone());
        self.sent.insert(delta.session.clone(), Instant::now());
    }

    /// LM4: a task is gone; the child drops what it holds of it. Kept until
    /// the child says `dropped`, and sent again to each new child (LM4 review).
    pub fn drop_session(&mut self, project: &str, session: &str) {
        self.in_flight.remove(session);
        self.sent.remove(session);
        self.drops.insert(session.to_owned(), project.to_owned());
        self.send(json!({"op": "drop", "project": project, "session": session}));
    }

    /// RB1: the tasks the runtime has in `project`; the child drops every
    /// other overlay. Sent after each new base (a running child only: the next
    /// base sends it again).
    pub fn retain(&mut self, project: &str, sessions: Vec<String>) {
        self.send(json!({"op": "retain", "project": project, "sessions": sessions}));
    }

    /// Deltas that ended since the last call: (session, delivered).
    pub fn take_finished(&mut self) -> Vec<(String, Finished)> {
        std::mem::take(&mut self.finished)
    }

    /// Projects whose base finished since the last call.
    pub fn take_rebased(&mut self) -> Vec<String> {
        std::mem::take(&mut self.rebased)
    }

    pub fn forget(&mut self, project: &str) {
        self.coordination.remove(project);
        self.slow.remove(project);
        if self.projects.remove(project).is_some() {
            self.send(json!({"op": "forget", "project": project}));
        }
    }

    /// CO1: a project's counts as the child sent them (none sent: unchanged).
    fn adopt_coordination(&mut self, project: &str, counts: &Value) {
        // Only a followed project's (CO1 review: a late event after `forget`).
        if !self.projects.contains_key(project) {
            return;
        }
        if let (Some(pairs), Some(warnings)) =
            (counts["pairs"].as_u64(), counts["warnings"].as_u64())
        {
            self.coordination
                .insert(project.to_owned(), (pairs, warnings));
        }
    }

    /// CO1: `activity.read`'s `coordination`: for each followed project whose
    /// live tasks' overlays were counted, `{revision, pairs, warnings}`, where
    /// `revision` is its `overlays` count (it moves when a pair can have).
    pub fn coordination(&self) -> Value {
        let mut out = Map::new();
        for (project, (pairs, warnings)) in &self.coordination {
            if self.projects.contains_key(project) {
                out.insert(
                    project.clone(),
                    json!({"revision": self.overlays.get(project).copied().unwrap_or(0),
                           "pairs": pairs, "warnings": warnings}),
                );
            }
        }
        Value::Object(out)
    }

    /// `activity.read`'s `codegraph`: each followed project's state.
    pub fn statuses(&self) -> Value {
        let mut out = Map::new();
        for (project, t) in &self.projects {
            let state = if t.state == State::Building && self.paused {
                "paused"
            } else {
                t.state.as_str()
            };
            let mut status = json!({
                "state": state,
                "generation": t.wanted.generation,
                "files_done": t.files_done,
                "files_total": t.files_total,
            });
            if let Some(reason) = &t.reason {
                status["reason"] = json!(reason);
            }
            if let Some(read) = t.files_read {
                status["files_read"] = json!(read);
            }
            // PL26: its last complete index is still served, its files readable.
            if t.updating && matches!(state, "queued" | "building" | "paused") {
                status["updating"] = json!(true);
            }
            // LM10a review: the base's symbol pass not yet done.
            if t.symbols_pending {
                status["symbols"] = json!("pending");
            }
            // LM4: the tasks' deltas done in this runtime.
            if let Some(deltas) = self.deltas.get(project) {
                status["deltas"] = json!(deltas);
            }
            // LM5a: moves when a task's overlay changes; `project.map.live` has it.
            if let Some(overlays) = self.overlays.get(project) {
                status["overlays"] = json!(overlays);
            }
            out.insert(project.clone(), status);
        }
        Value::Object(out)
    }

    fn crashed(&mut self) {
        let now = Instant::now();
        self.crashes.push_back(now);
        while self
            .crashes
            .front()
            .is_some_and(|t| now.duration_since(*t) > CRASH_WINDOW)
        {
            self.crashes.pop_front();
        }
        if self.crashes.len() > MAX_RESPAWNS {
            diag!(
                "codegraph: the indexer stopped {} times in ten minutes; not restarted",
                self.crashes.len()
            );
            self.stopped = true;
            for t in self.projects.values_mut() {
                if matches!(t.state, State::Queued | State::Building) {
                    t.state = State::Failed;
                    t.reason = Some("indexer_stopped".into());
                }
            }
        }
    }

    fn spawn(&mut self) -> Result<()> {
        let mut command = Command::new(std::env::current_exe()?);
        command
            .arg("index")
            .arg("--data-dir")
            .arg(&self.data)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .process_group(0);
        crate::workspace::clean_git(&mut command);
        let mut child = crate::descriptors::spawn(&mut command).context("start the indexer")?;
        let stdin = child.stdin.take();
        let stdout = child.stdout.take().context("the indexer's output")?;
        self.epoch += 1;
        let (epoch, notify) = (self.epoch, Arc::clone(&self.notify));
        self.running = Some(Running {
            child,
            stdin,
            epoch,
            recycling: false,
        });
        self.paused = false;
        std::thread::Builder::new()
            .name("atlas-codegraph-events".into())
            .spawn(move || {
                for line in std::io::BufReader::new(stdout).lines() {
                    let Ok(line) = line else { break };
                    match serde_json::from_str::<Value>(&line) {
                        Ok(value) => notify(Event {
                            epoch,
                            line: Some(value),
                        }),
                        Err(_) => diag!("codegraph: an indexer line that isn't JSON"),
                    }
                }
                notify(Event { epoch, line: None });
            })?;
        // Drops not yet confirmed go to every new child (LM4 review).
        let drops: Vec<(String, String)> = self
            .drops
            .iter()
            .map(|(s, p)| (s.clone(), p.clone()))
            .collect();
        for (session, project) in drops {
            self.send(json!({"op": "drop", "project": project, "session": session}));
        }
        Ok(())
    }

    /// SK2a: a delta that reached its overlay more than `SLOW` after its first
    /// change is logged with where the time went: waiting in the indexer
    /// (behind other deltas or a build) and each phase of applying it. At
    /// most one line a project every `SLOW_EVERY`, counting the others.
    fn log_slow(&mut self, project: &str, session: &str, line: &Value) {
        let in_indexer = self
            .sent
            .remove(session)
            .map(|t| t.elapsed().as_millis() as u64);
        let age = line["observed_at"]
            .as_i64()
            .map(|at| crate::protocol::now().saturating_sub(at).max(0) as u64);
        let Some(age) = age.filter(|ms| *ms >= SLOW.as_millis() as u64) else {
            return;
        };
        let (count, last) = self.slow.entry(project.to_owned()).or_default();
        *count += 1;
        if last.is_some_and(|t| t.elapsed() < SLOW_EVERY) {
            return;
        }
        let ms = &line["ms"];
        let applying: u64 = ms
            .as_object()
            .into_iter()
            .flatten()
            .filter_map(|(_, v)| v.as_u64())
            .sum();
        let relist = if line["relist"] == true {
            ", a relist"
        } else {
            ""
        };
        diag!(
            "codegraph: {project}: task {session}'s delta reached its overlay {age} ms after its first change ({} paths{relist}): {} ms in the indexer, {applying} ms applying it {}; {} slow since the last line",
            line["paths"].as_u64().unwrap_or(0),
            in_indexer.map_or("?".into(), |ms| ms.to_string()),
            serde_json::to_string(ms).unwrap_or_default(),
            *count - 1,
        );
        *count = 0;
        *last = Some(Instant::now());
    }

    fn send(&mut self, value: Value) {
        let Some(running) = &mut self.running else {
            return;
        };
        let written = running.stdin.as_mut().is_some_and(|stdin| {
            writeln!(stdin, "{value}")
                .and_then(|()| stdin.flush())
                .is_ok()
        });
        if !written {
            // Its end of output follows; the next child gets the work.
            running.stdin.take();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_project_waiting_for_its_update_says_so_at_once() {
        // PL26 review: every project an update waits for shows its last index's
        // tiles, not only the one building.
        use crate::codegraph::store::{BaseMeta, Status, Store};
        let temp = tempfile::tempdir().unwrap();
        let project = "0f0e0c0a-0000-4000-8000-000000000026";
        let dir = super::super::base::project_dir(temp.path(), project).unwrap();
        std::fs::create_dir_all(&dir).unwrap();
        let mut store = Store::open(&dir).unwrap().store;
        let older = BaseMeta {
            extractor: "pl26-older.v0".into(),
            generation: 1,
            head: "a".repeat(40),
            index_sha256: String::new(),
            publication_id: "pub-1".into(),
        };
        store.begin_base(&older, "sha256:listing").unwrap();
        store.finish_base(Status::Complete, &[]).unwrap();
        drop(store);
        let mut indexer = Indexer::new(temp.path(), |_| {});
        let request = |project: &str| Request {
            project: project.into(),
            generation: 2,
            publication_id: "pub-2".into(),
            root: PathBuf::from("/unused"),
            common: PathBuf::from("/unused"),
        };
        let fresh = "0f0e0c0a-0000-4000-8000-000000000027";
        indexer.follow(vec![request(project), request(fresh)]);
        let statuses = indexer.statuses();
        assert_eq!(statuses[project]["state"], "queued");
        assert_eq!(statuses[project]["updating"], true);
        assert!(
            statuses[fresh].get("updating").is_none(),
            "a first build is no update"
        );
    }

    #[test]
    fn a_base_whose_git_was_slow_is_asked_for_again_a_few_times() {
        let temp = tempfile::tempdir().unwrap();
        let mut indexer = Indexer::new(temp.path(), |_| {});
        let request = |generation: u64| Request {
            project: "p".into(),
            generation,
            publication_id: format!("sha256:{generation}"),
            root: temp.path().into(),
            common: temp.path().into(),
        };
        let fail = |indexer: &mut Indexer, generation: u64, message: &str| {
            indexer.projects.get_mut("p").unwrap().sent = Some(0);
            indexer.event(Event {
                epoch: 0,
                line: Some(
                    json!({"event": "error", "project": "p", "generation": generation,
                                  "message": message}),
                ),
            });
            let t = &indexer.projects["p"];
            (t.state, t.sent)
        };
        indexer.follow(vec![request(1)]);
        let slow = format!(
            "list the files: {}; refresh to try again",
            crate::review_retry::TIMED_OUT
        );
        for _ in 0..SLOW_GIT_RETRIES {
            assert_eq!(fail(&mut indexer, 1, &slow), (State::Queued, None));
        }
        assert_eq!(fail(&mut indexer, 1, &slow).0, State::Failed);
        assert_eq!(indexer.statuses()["p"]["reason"], slow);
        // The next map starts over; another failure isn't asked again.
        indexer.follow(vec![request(2)]);
        assert_eq!(fail(&mut indexer, 2, &slow).0, State::Queued);
        assert_eq!(fail(&mut indexer, 2, "no such map").0, State::Failed);
    }

    #[test]
    fn changed_and_dropped_overlays_move_the_count_and_unchanged_ones_dont() {
        let temp = tempfile::tempdir().unwrap();
        let mut indexer = Indexer::new(temp.path(), |_| {});
        let line = |value: Value| Event {
            epoch: 0,
            line: Some(value),
        };
        indexer.event(line(
            json!({"event": "delta_done", "project": "p", "session": "s", "changed": false}),
        ));
        assert_eq!(
            indexer.overlays.get("p"),
            None,
            "an unchanged overlay is no change"
        );
        indexer.event(line(
            json!({"event": "delta_done", "project": "p", "session": "s", "changed": true}),
        ));
        indexer.event(line(
            json!({"event": "dropped", "project": "p", "session": "s"}),
        ));
        assert_eq!(indexer.overlays.get("p"), Some(&2));
    }

    #[test]
    fn a_task_s_edge_note_is_logged_once_while_it_holds() {
        // RB3 (LM5b review): the notes logged are kept, so the same note on
        // the next delta isn't logged again, and none clears them.
        let temp = tempfile::tempdir().unwrap();
        let mut indexer = Indexer::new(temp.path(), |_| {});
        let line = |value: Value| Event {
            epoch: 0,
            line: Some(value),
        };
        let note = json!([{"code": "overlay_edges_budget", "message": "6 changed files past the first 1024"}]);
        for _ in 0..2 {
            indexer.event(line(
                json!({"event": "delta_done", "project": "p", "session": "s",
                                       "changed": true, "edge_notes": note}),
            ));
            assert_eq!(
                indexer.notes_logged.get("s").map(Vec::len),
                Some(1),
                "held, not logged again"
            );
        }
        indexer.event(line(
            json!({"event": "delta_done", "project": "p", "session": "s",
                                   "changed": true, "edge_notes": []}),
        ));
        assert!(indexer.notes_logged.is_empty(), "gone with the note");
        // A delta that says nothing of edges (a failed one) keeps them as they were.
        indexer.event(line(
            json!({"event": "delta_done", "project": "p", "session": "s",
                                   "changed": true, "edge_notes": note}),
        ));
        indexer.event(line(
            json!({"event": "delta_done", "project": "p", "session": "s",
                                   "failed": "x"}),
        ));
        assert_eq!(indexer.notes_logged.get("s").map(Vec::len), Some(1));
    }

    #[test]
    fn the_child_s_coordination_counts_are_kept_until_the_next_and_go_with_the_project() {
        let temp = tempfile::tempdir().unwrap();
        let mut indexer = Indexer::new(temp.path(), |_| {});
        let line = |value: Value| Event {
            epoch: 0,
            line: Some(value),
        };
        // A project not followed is no project's counts.
        indexer.event(line(
            json!({"event": "delta_done", "project": "p", "session": "s",
                                   "changed": true, "coordination": {"pairs": 9, "warnings": 9}}),
        ));
        assert!(indexer.coordination.is_empty());
        indexer.follow(vec![Request {
            project: "p".into(),
            generation: 1,
            publication_id: "sha256:p".into(),
            root: temp.path().into(),
            common: temp.path().into(),
        }]);
        indexer.event(line(
            json!({"event": "delta_done", "project": "p", "session": "s",
                                   "changed": true, "coordination": {"pairs": 1, "warnings": 2}}),
        ));
        assert_eq!(indexer.coordination, [("p".to_owned(), (1, 2))].into());
        // A delta that changed nothing sends none: the counts stay.
        indexer.event(line(
            json!({"event": "delta_done", "project": "p", "session": "s",
                                   "changed": false, "coordination": null}),
        ));
        assert_eq!(indexer.coordination.get("p"), Some(&(1, 2)));
        indexer.event(line(
            json!({"event": "dropped", "project": "p", "session": "s",
                                   "coordination": {"pairs": 0, "warnings": 0}}),
        ));
        assert_eq!(indexer.coordination.get("p"), Some(&(0, 0)));
        indexer.forget("p");
        assert!(indexer.coordination.is_empty());
        // RB1: a base's counts and a retain's drops count too.
        indexer.follow(vec![Request {
            project: "p".into(),
            generation: 2,
            publication_id: "sha256:p".into(),
            root: temp.path().into(),
            common: temp.path().into(),
        }]);
        let before = indexer.overlays.get("p").copied().unwrap_or(0);
        indexer.event(line(
            json!({"event": "retained", "project": "p", "dropped": ["x", "y"],
                                   "coordination": {"pairs": 0, "warnings": 0}}),
        ));
        assert_eq!(indexer.overlays.get("p").copied().unwrap_or(0), before + 2);
        indexer.event(line(
            json!({"event": "base_done", "project": "p", "generation": 2,
                                   "coordination": {"pairs": 3, "warnings": 2}}),
        ));
        assert_eq!(indexer.coordination.get("p"), Some(&(3, 2)));
        indexer.forget("p");
        // A late event after `forget` doesn't bring them back.
        indexer.event(line(
            json!({"event": "delta_done", "project": "p", "session": "s",
                                   "changed": true, "coordination": {"pairs": 1, "warnings": 0}}),
        ));
        assert!(indexer.coordination.is_empty());
    }
}
