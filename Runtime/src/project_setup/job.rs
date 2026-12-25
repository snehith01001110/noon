//! FD2: `project.setup`, the job that sets up version control in a folder.
//! It runs on a worker of its own, one at a time, journaled (`journal.rs`)
//! before it writes anything; the client polls `project.setup.operation` and
//! may call `project.setup.cancel` until the commit starts.
use super::journal::{connect, remove_journal, undo, write_journal, Birth, Index, Journal};
use super::{Inspection, Kind};
use crate::git_ops::{self, Tail};
use anyhow::{bail, Result};
use rusqlite::Connection;
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    process::Command,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};

/// `git add -A` and `git commit` each: a 2 GiB folder hashes for minutes on a
/// slow disk.
pub(super) const STEP_DEADLINE: Duration = Duration::from_secs(600);
/// `git init` and the configuration writes.
const SHORT_DEADLINE: Duration = Duration::from_secs(60);
/// Records kept for `project.setup.operation`.
const KEPT: usize = 16;
const COMMIT_MESSAGE: &str = "Initial commit";

#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Identity {
    pub name: String,
    pub email: String,
}

/// `project.setup`'s parameters.
#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub path: String,
    #[serde(default)]
    pub exclude: Vec<String>,
    #[serde(default)]
    pub identity: Option<Identity>,
}
impl Request {
    /// Checks the shape before any work: paths relative and plain, an identity
    /// Git accepts.
    pub fn validate(&self) -> Result<()> {
        if self.path.is_empty() || self.path.len() > 4096 {
            bail!("path must be 1 to 4096 bytes");
        }
        if self.exclude.len() > 10_000 {
            bail!("at most 10,000 exclude paths");
        }
        for path in &self.exclude {
            if path.is_empty()
                || path.len() > 1024
                || path.starts_with('/')
                || path.chars().any(char::is_control)
                || path
                    .split('/')
                    .any(|c| c.is_empty() || c == "." || c == "..")
            {
                bail!("exclude paths are relative folder paths inside the project");
            }
        }
        if let Some(identity) = &self.identity {
            for (field, value) in [("name", &identity.name), ("email", &identity.email)] {
                let value = value.trim();
                if value.is_empty()
                    || value.len() > 255
                    || value
                        .chars()
                        .any(|c| c.is_control() || c == '<' || c == '>')
                {
                    bail!("identity {field} must be 1 to 255 characters, without < or >");
                }
            }
        }
        Ok(())
    }
}

/// The running or last setup, shared between its worker (which fills it) and
/// the control loop (which reads it, and registers the project).
pub struct Record {
    pub operation_id: String,
    pub path: String,
    pub root: Option<PathBuf>,
    pub kind: Option<&'static str>,
    pub state: &'static str,
    pub started_at: i64,
    pub finished_at: Option<i64>,
    pub reason: Option<String>,
    pub detail: Option<String>,
    /// False once the commit starts: it finishes.
    pub cancellable: bool,
    pub entries: Option<u64>,
    /// `project.add`'s reply, once registered.
    pub project: Option<Value>,
    /// What an interrupted or cancelled setup removed and what it left.
    pub removed: Vec<String>,
    pub left: Vec<String>,
    pub output: Arc<Mutex<Tail>>,
}
impl Record {
    pub fn new(operation_id: String, path: String) -> Self {
        Self {
            operation_id,
            path,
            root: None,
            kind: None,
            state: "checking",
            started_at: crate::protocol::now(),
            finished_at: None,
            reason: None,
            detail: None,
            cancellable: true,
            entries: None,
            project: None,
            removed: vec![],
            left: vec![],
            output: Arc::new(Mutex::new(Tail::default())),
        }
    }
    pub fn running(&self) -> bool {
        !matches!(self.state, "done" | "failed" | "cancelled" | "refused")
    }
    pub fn to_json(&self) -> Value {
        let (output, truncated) = self.output.lock().unwrap_or_else(|e| e.into_inner()).text();
        json!({
            "operation_id": self.operation_id,
            "path": self.path,
            "root": self.root.as_ref().map(|r| r.to_string_lossy()),
            "kind": self.kind,
            "state": self.state,
            "started_at": self.started_at,
            "finished_at": self.finished_at,
            "reason": self.reason,
            "detail": self.detail,
            "cancellable": self.running() && self.cancellable && self.state != "registering",
            "entries": self.entries,
            "project": self.project,
            "removed": self.removed,
            "left": self.left,
            "output": output,
            "output_truncated": truncated,
        })
    }
    pub(super) fn end(
        &mut self,
        state: &'static str,
        reason: Option<&str>,
        detail: Option<String>,
    ) {
        self.state = state;
        self.reason = reason.map(str::to_owned);
        self.detail = detail.filter(|d| !d.is_empty());
        self.finished_at = Some(crate::protocol::now());
    }
}

fn lock(record: &Mutex<Record>) -> std::sync::MutexGuard<'_, Record> {
    record.lock().unwrap_or_else(|e| e.into_inner())
}

/// One setup handed to its worker.
pub struct Job {
    pub request: Request,
    /// The runtime database (the worker's own connection writes the journal).
    pub database: PathBuf,
    /// Where a repository's index is kept meanwhile (`<data>/project-setup`).
    pub backups: PathBuf,
    pub record: Arc<Mutex<Record>>,
    pub cancel: Arc<AtomicBool>,
}

struct Op {
    record: Arc<Mutex<Record>>,
    cancel: Arc<AtomicBool>,
    thread: Option<std::thread::JoinHandle<()>>,
}

/// The control loop's setups: the running one and the last few.
#[derive(Default)]
pub struct Setups {
    ops: HashMap<String, Op>,
    order: Vec<String>,
    /// The `project.inspect` running on its own lane (its key among the
    /// server's inspection jobs): one at a time, never one of the two shared
    /// inspection slots, so Add Project isn't refused while Changes, files
    /// and the map read (FD3 review).
    pub inspecting: Option<u64>,
}
impl Setups {
    /// Setups still running (a worker, or a commit waiting to be registered).
    pub fn running(&self) -> usize {
        self.ops
            .values()
            .filter(|o| o.thread.is_some() || lock(&o.record).running())
            .count()
    }
    /// At shutdown: a setup still adding stops and removes what it made; a
    /// commit finishes (the next start registers it).
    pub fn cancel_all(&self) {
        for op in self.ops.values() {
            op.cancel.store(true, Ordering::SeqCst);
        }
    }
    pub fn get(&self, operation_id: &str) -> Value {
        self.ops
            .get(operation_id)
            .map_or(Value::Null, |o| lock(&o.record).to_json())
    }
    /// `project.setup.cancel`: whether it was asked to stop (not once the
    /// commit started).
    pub fn cancel(&self, operation_id: &str) -> bool {
        let Some(op) = self.ops.get(operation_id) else {
            return false;
        };
        let record = lock(&op.record);
        let asked = record.running() && record.cancellable && record.state != "registering";
        if asked {
            op.cancel.store(true, Ordering::SeqCst);
        }
        asked
    }
    fn keep(&mut self, id: String, op: Op) {
        self.ops.insert(id.clone(), op);
        self.order.push(id);
        while self.order.len() > KEPT {
            let oldest = self.order[0].clone();
            if self.ops.get(&oldest).is_some_and(|o| o.thread.is_some()) {
                break;
            }
            self.ops.remove(&oldest);
            self.order.remove(0);
        }
    }
    /// A finished record (the start-up sweep's).
    pub fn insert(&mut self, record: Record) {
        let id = record.operation_id.clone();
        self.keep(
            id,
            Op {
                record: Arc::new(Mutex::new(record)),
                cancel: Arc::new(AtomicBool::new(false)),
                thread: None,
            },
        );
    }
    /// `project.setup`: starts the worker, or refuses while another runs.
    pub fn start(
        &mut self,
        request: Request,
        database: PathBuf,
        backups: PathBuf,
    ) -> Result<Value> {
        request.validate()?;
        if self.running() > 0 {
            return Ok(git_ops::refused(
                "busy",
                "Noon is already setting up version control in a folder; wait for it or cancel it",
            ));
        }
        let operation_id = crate::ids::Uuid::new_v4().to_string();
        let record = Arc::new(Mutex::new(Record::new(
            operation_id.clone(),
            request.path.clone(),
        )));
        let cancel = Arc::new(AtomicBool::new(false));
        let job = Job {
            request,
            database,
            backups,
            record: Arc::clone(&record),
            cancel: Arc::clone(&cancel),
        };
        let thread = std::thread::Builder::new()
            .name("atlas-project-setup".into())
            .spawn(move || {
                let record = Arc::clone(&job.record);
                if std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| run(&job))).is_err() {
                    let mut record = lock(&record);
                    if record.running() && record.state != "registering" {
                        record.end(
                            "failed",
                            Some("git_failed"),
                            Some("The setup ended unexpectedly".into()),
                        );
                    }
                }
            })?;
        self.keep(
            operation_id.clone(),
            Op {
                record,
                cancel,
                thread: Some(thread),
            },
        );
        Ok(json!({"result":"started","operation_id":operation_id}))
    }
    /// Joins finished workers; returns the setups whose commit is made and
    /// that wait to be registered (on the control loop, as `project.add`).
    pub fn due(&mut self) -> Vec<(Arc<Mutex<Record>>, String)> {
        let mut due = vec![];
        for op in self.ops.values_mut() {
            if op.thread.as_ref().is_some_and(|t| t.is_finished()) {
                let _ = op.thread.take().map(|t| t.join());
                let record = lock(&op.record);
                if record.state == "registering" {
                    due.push((Arc::clone(&op.record), record.operation_id.clone()));
                }
            }
        }
        due
    }
}

/// How a step ended early.
struct Stop {
    state: &'static str,
    reason: &'static str,
    detail: String,
}
fn refuse(reason: &'static str, detail: impl Into<String>) -> Stop {
    Stop {
        state: "refused",
        reason,
        detail: detail.into(),
    }
}
fn fail(reason: &'static str, detail: impl Into<String>) -> Stop {
    Stop {
        state: "failed",
        reason,
        detail: detail.into(),
    }
}
fn cancelled() -> Stop {
    Stop {
        state: "cancelled",
        reason: "cancelled",
        detail: String::new(),
    }
}
impl From<anyhow::Error> for Stop {
    fn from(error: anyhow::Error) -> Self {
        fail("git_failed", format!("{error:#}"))
    }
}

fn set_state(job: &Job, state: &'static str) {
    lock(&job.record).state = state;
    note(job, &format!("{state}\n"));
}
fn note(job: &Job, line: &str) {
    let output = Arc::clone(&lock(&job.record).output);
    output.lock().unwrap_or_else(|e| e.into_inner()).note(line);
}

/// Test-only: holds the setup at a step (`ATLAS_TEST_SETUP_PAUSE=adding:30`)
/// so the suite can stop or kill the runtime there. Debug builds only.
fn pause(step: &str, cancel: &AtomicBool) {
    #[cfg(debug_assertions)]
    if let Some((at, seconds)) = std::env::var("ATLAS_TEST_SETUP_PAUSE").ok().and_then(|v| {
        v.split_once(':')
            .map(|(a, s)| (a.to_owned(), s.parse::<u64>().ok()))
    }) {
        if at == step {
            let end = std::time::Instant::now() + Duration::from_secs(seconds.unwrap_or(30));
            while std::time::Instant::now() < end && !cancel.load(Ordering::SeqCst) {
                std::thread::sleep(Duration::from_millis(20));
            }
        }
    }
    let _ = (step, cancel);
}

/// Git for a plain folder's setup: the user's Git and identity, with hooks
/// and fsmonitor off (Noon's own repository has none; a global
/// `core.hooksPath` doesn't run for it).
fn folder_git(root: &Path) -> Command {
    let mut command = git_ops::user_git(root);
    command.args([
        "-c",
        "core.hooksPath=/dev/null",
        "-c",
        "core.fsmonitor=false",
    ]);
    command
}
/// Git for a step: a plain folder's, or for a repository the user made, the
/// user's own Git (their hooks run, as their own `git commit` would).
fn step_git(root: &Path, unborn: bool) -> Command {
    if unborn {
        git_ops::user_git(root)
    } else {
        folder_git(root)
    }
}

/// The `.gitignore` Noon writes: a comment, then one line per folder,
/// anchored at the root, Git's special characters escaped.
pub fn gitignore(exclude: &[String], today: &str) -> String {
    let mut text = format!("# Left out of version control by Noon on {today}; edit freely.\n");
    for path in exclude {
        if path == super::DS_STORE {
            text.push_str(".DS_Store\n");
            continue;
        }
        text.push('/');
        for c in path.chars() {
            if matches!(c, '\\' | '*' | '?' | '[') {
                text.push('\\');
            }
            text.push(c);
        }
        if text.ends_with(' ') {
            text.pop();
            text.push_str("\\ ");
        }
        text.push_str("/\n");
    }
    text
}

/// Today in UTC, `YYYY-MM-DD`.
fn today() -> String {
    let days = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
        / 86_400;
    // Howard Hinnant's civil-from-days.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02}")
}

/// The identity the sheet asked for, in the repository's own configuration
/// only (never `--global`). A repository with no commits gets it only after
/// its commit, so a refused commit leaves its configuration as it was.
fn save_identity(job: &Job, root: &Path) {
    let Some(identity) = &job.request.identity else {
        return;
    };
    let tail = Arc::clone(&lock(&job.record).output);
    for (key, value) in [
        ("user.name", &identity.name),
        ("user.email", &identity.email),
    ] {
        let mut command = folder_git(root);
        command.args(["config", "--local", key, value.trim()]);
        let ran = git_ops::execute_into(
            command,
            SHORT_DEADLINE,
            &AtomicBool::new(false),
            git_ops::STOP,
            Arc::clone(&tail),
            None,
        );
        if !ran.is_ok_and(|r| r.success()) {
            note(
                job,
                &format!("could not save {key} in the repository's configuration\n"),
            );
        }
    }
}

/// Whether `rel` is still a heavy folder of `root` (or the `.DS_Store`
/// pattern): every step a real folder, never a link, the last one heavy.
fn heavy_exclude(root: &Path, rel: &str) -> bool {
    if rel == super::DS_STORE {
        return true;
    }
    let mut path = root.to_path_buf();
    for component in rel.split('/') {
        path.push(component);
        if !std::fs::symlink_metadata(&path).is_ok_and(|m| m.is_dir()) {
            return false;
        }
    }
    let parent = path.parent().unwrap_or(root);
    let parent_name = rel.rsplit('/').nth(1).map(str::as_bytes);
    let name = rel.rsplit('/').next().unwrap_or(rel);
    super::heavy_folder(name.as_bytes(), parent, parent_name)
}

fn run(job: &Job) {
    let request = &job.request;
    set_state(job, "checking");
    let inspection = super::inspect(&request.path, super::ceiling());
    let checked = check(job, &inspection);
    let (journal, plan_entries) = match checked {
        Ok(found) => found,
        Err(stop) => {
            lock(&job.record).end(stop.state, Some(stop.reason), Some(stop.detail));
            return;
        }
    };
    {
        let mut record = lock(&job.record);
        record.root = Some(PathBuf::from(&journal.root));
        record.kind = Some(if journal.creates_git {
            "folder"
        } else {
            "unborn"
        });
        record.entries = Some(plan_entries);
    }
    // Journal first: nothing in the folder is written before this succeeds.
    let conn = match connect(&job.database) {
        Ok(conn) => conn,
        Err(error) => {
            lock(&job.record).end("failed", Some("journal_failed"), Some(format!("{error:#}")));
            return;
        }
    };
    let operation_id = lock(&job.record).operation_id.clone();
    let mut journal = journal;
    if let Err(error) = write_journal(&conn, &operation_id, &journal) {
        lock(&job.record).end("failed", Some("journal_failed"), Some(format!("{error:#}")));
        return;
    }
    match act(job, &conn, &operation_id, &mut journal) {
        Ok(()) => {
            pause("registering", &AtomicBool::new(false));
            set_state(job, "registering");
        }
        Err(stop) => {
            let (removed, left) = undo(&journal);
            for line in removed.iter().map(|r| format!("removed {r}\n")) {
                note(job, &line);
            }
            if left.is_empty() {
                remove_journal(&conn, &operation_id, &job.backups);
            }
            let mut record = lock(&job.record);
            record.removed = removed;
            record.left = left;
            record.end(stop.state, Some(stop.reason), Some(stop.detail));
        }
    }
}

/// The checks before anything is written: `inspect`'s refusals again, the
/// excludes, the identity. The journal entry to write, and the entries count.
fn check(job: &Job, inspection: &Inspection) -> std::result::Result<(Journal, u64), Stop> {
    let request = &job.request;
    let unborn = match &inspection.kind {
        Kind::Folder => false,
        Kind::Unborn { .. } => true,
        Kind::Repository(root) => {
            return Err(refuse("repository", root.to_string_lossy()));
        }
        Kind::Refused("too_many_entries", detail) => return Err(fail("too_large", detail.clone())),
        Kind::Refused(reason, detail) => return Err(refuse(reason, detail.clone())),
        Kind::GitUnavailable(reason) => return Err(refuse("git_unavailable", reason.clone())),
    };
    let plan = inspection
        .plan
        .as_ref()
        .ok_or_else(|| fail("git_failed", "no plan"))?;
    let root = inspection.root();
    if !request.exclude.is_empty() {
        if unborn || plan.has_gitignore {
            return Err(refuse(
                "exclude_not_allowed",
                "Noon writes a .gitignore only into a folder that has neither Git nor a .gitignore",
            ));
        }
        if let Some(path) = request.exclude.iter().find(|p| !heavy_exclude(root, p)) {
            return Err(refuse("invalid_exclude", path.clone()));
        }
    }
    if request.identity.is_none() && (plan.name.is_none() || plan.email.is_none()) {
        return Err(refuse(
            "identity_missing",
            "Git has no name and email for the first commit; send `identity`",
        ));
    }
    let mut exclude = request.exclude.clone();
    exclude.sort();
    exclude.dedup();
    let gitignore = (!unborn && !exclude.is_empty()).then(|| gitignore(&exclude, &today()));
    Ok((
        Journal {
            root: root.to_string_lossy().into_owned(),
            kind: if unborn { "unborn" } else { "folder" }.into(),
            step: "checking".into(),
            started_at: crate::protocol::now(),
            creates_git: !unborn,
            git: None,
            gitignore,
            index: None,
        },
        plan.walk.entries,
    ))
}

/// The steps after the journal: each journaled before it acts.
fn act(
    job: &Job,
    conn: &Connection,
    id: &str,
    journal: &mut Journal,
) -> std::result::Result<(), Stop> {
    let root = PathBuf::from(&journal.root);
    let unborn = !journal.creates_git;
    let tail = Arc::clone(&lock(&job.record).output);
    let run_git = |command: Command, deadline: Duration, cancel: &AtomicBool| {
        git_ops::execute_into(
            command,
            deadline,
            cancel,
            git_ops::STOP,
            Arc::clone(&tail),
            None,
        )
    };
    if unborn {
        // The index as it was, so a cancel or a failed hook leaves the
        // repository as it found it.
        let index = crate::workspace::git(
            &root,
            &["rev-parse", "--path-format=absolute", "--git-path", "index"],
        )?;
        let backup = job.backups.join(format!("{id}.index"));
        let existed = std::fs::symlink_metadata(&index).is_ok_and(|m| m.is_file());
        if existed {
            std::fs::create_dir_all(&job.backups).map_err(anyhow::Error::from)?;
            std::fs::copy(&index, &backup).map_err(anyhow::Error::from)?;
        }
        let git_dir = Path::new(&index).parent().and_then(Birth::of);
        journal.index = Some(Index {
            path: index,
            backup: existed.then(|| backup.to_string_lossy().into_owned()),
            git_dir,
        });
        write_journal(conn, id, journal)?;
    } else {
        set_state(job, "initializing");
        if job.cancel.load(Ordering::SeqCst) {
            return Err(cancelled());
        }
        if std::fs::symlink_metadata(root.join(".git")).is_ok() {
            return Err(refuse(
                "repository",
                "A .git appeared in the folder meanwhile",
            ));
        }
        journal.step = "initializing".into();
        write_journal(conn, id, journal)?;
        let mut command = folder_git(&root);
        command.args(["init", "-q", "-b", super::BRANCH]);
        let ran = run_git(command, SHORT_DEADLINE, &job.cancel)?;
        // A `.git` born before the journal isn't the one this `init` made.
        let started = journal.started_at;
        journal.git = Birth::of(&root.join(".git"))
            .filter(|b| b.created.is_none_or(|(s, _)| s * 1000 + 2000 >= started));
        if journal.git.is_some() {
            write_journal(conn, id, journal)?;
        }
        if ran.cancelled {
            return Err(cancelled());
        }
        if !ran.success() {
            return Err(fail("git_failed", ran.output));
        }
        // Noon's own repository: its identity is set before the commit (the
        // undo removes it with the `.git`).
        save_identity(job, &root);
    }
    if let Some(text) = journal.gitignore.clone() {
        set_state(job, "writing_gitignore");
        journal.step = "writing_gitignore".into();
        write_journal(conn, id, journal)?;
        use std::io::Write;
        let written = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(root.join(".gitignore"))
            .and_then(|mut file| {
                file.write_all(text.as_bytes())
                    .and_then(|_| file.sync_all())
            });
        if let Err(error) = written {
            // Not Noon's if it was there first: the undo compares its content.
            return Err(fail(
                "unwritable",
                format!("Could not write .gitignore: {error}"),
            ));
        }
    }
    set_state(job, "adding");
    journal.step = "adding".into();
    write_journal(conn, id, journal)?;
    pause("adding", &job.cancel);
    if job.cancel.load(Ordering::SeqCst) {
        return Err(cancelled());
    }
    let mut command = step_git(&root, unborn);
    command.args(["add", "-A"]);
    let ran = run_git(command, STEP_DEADLINE, &job.cancel)?;
    if ran.cancelled {
        return Err(cancelled());
    }
    if ran.timed_out {
        return Err(fail(
            "timeout",
            "Recording the files took more than 10 minutes",
        ));
    }
    if !ran.success() {
        return Err(fail("git_failed", ran.output));
    }
    {
        // From here the commit finishes; the flag is read under the record's
        // lock, as `cancel` sets it.
        let mut record = lock(&job.record);
        if job.cancel.load(Ordering::SeqCst) {
            return Err(cancelled());
        }
        record.cancellable = false;
    }
    set_state(job, "committing");
    journal.step = "committing".into();
    write_journal(conn, id, journal)?;
    let mut command = step_git(&root, unborn);
    if let Some(identity) = &job.request.identity {
        command
            .arg("-c")
            .arg(format!("user.name={}", identity.name.trim()))
            .arg("-c")
            .arg(format!("user.email={}", identity.email.trim()));
    }
    command.args(["commit", "-q", "--allow-empty", "-m", COMMIT_MESSAGE]);
    let ran = run_git(command, STEP_DEADLINE, &AtomicBool::new(false))?;
    if !ran.success() {
        let hook =
            unborn && git_ops::refusing_hook(&root, &AtomicBool::new(false)).unwrap_or(false);
        return Err(if ran.timed_out {
            fail("timeout", "The first commit took more than 10 minutes")
        } else if hook {
            fail("hook_failed", ran.output)
        } else {
            fail("git_failed", ran.output)
        });
    }
    if unborn {
        save_identity(job, &root);
    }
    journal.step = "committed".into();
    let _ = write_journal(conn, id, journal);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests_are_checked_before_any_work() {
        let request = |exclude: &[&str], identity: Option<(&str, &str)>| Request {
            path: "/tmp/x".into(),
            exclude: exclude.iter().map(|s| s.to_string()).collect(),
            identity: identity.map(|(n, e)| Identity {
                name: n.into(),
                email: e.into(),
            }),
        };
        assert!(
            request(&["node_modules", "a/b/node_modules"], Some(("A", "a@b.c")))
                .validate()
                .is_ok()
        );
        for bad in ["/node_modules", "../x", "a//b", "a/./b", "a\nb", ""] {
            assert!(request(&[bad], None).validate().is_err(), "{bad:?}");
        }
        assert!(request(&[], Some(("", "a@b.c"))).validate().is_err());
        assert!(request(&[], Some(("A <x>", "a@b.c"))).validate().is_err());
    }

    #[test]
    fn the_gitignore_names_each_folder_from_the_root() {
        let text = gitignore(
            &[
                "node_modules".into(),
                "a b/[x]/build".into(),
                ".DS_Store".into(),
            ],
            "2026-11-09",
        );
        assert_eq!(
            text,
            "# Left out of version control by Noon on 2026-11-09; edit freely.\n/node_modules/\n/a b/\\[x]/build/\n.DS_Store\n"
        );
        assert_eq!(today().len(), 10);
    }
}
