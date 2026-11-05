//! CO3: merge forecasts. What merging two tasks, or a task into the project's
//! checked-out branch, would conflict on, from the worktrees' uncommitted
//! state, without touching an agent's index, a ref or a worktree.
//!
//! A task's state becomes a commit:
//! - a private temporary index holds its HEAD's tree (`read-tree`);
//! - its overlay's paths are hashed from its worktree into it
//!   (`update-index --add --remove -z --stdin`), so the cost is O(changed);
//! - `write-tree`, then `commit-tree` with a fixed identity, date and message
//!   (Git 2.39's `merge-tree` takes commits; the same state is the same
//!   commit).
//!
//! `merge-tree --write-tree --name-only -z --messages` then forecasts task
//! against task (live pairs that share a path or a dependency, CO1–CO2), and
//! each live task against the project's branch. Its output is parsed as the
//! preflight's (`integration::parse`). Objects written are unreachable, as the
//! preflight's are.
//!
//! One thread serves every project. An order (a project's coordination
//! revision moved, or 30 s passed) waits until 3 s pass with no newer one.
//! Task commits are memoized by the task's overlay digest and HEAD, merges by
//! their two commits, and at most two `merge-tree`s run a second.
//!
//! Git runs through `GitReader`: no inherited Git variables, trace2 off, hooks
//! and fsmonitor off, filters overridden. So a forecast is never one of the
//! task's own Git operations. A merge driver, a filtered changed file, an
//! overlay that isn't fully tracked, or more than `MAX_PATHS` changed paths
//! make a forecast unavailable, with the reason.
use crate::review::GitReader;
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    ffi::OsStr,
    path::{Path, PathBuf},
    sync::{mpsc, Arc, Mutex},
    time::{Duration, Instant},
};

/// Changed paths a task's forecast hashes at most, and the bytes they hold.
const MAX_PATHS: usize = 5_000;
const MAX_BYTES: i64 = 256 * 1024 * 1024;
/// Quiet before a project's forecast, and the longest an order waits.
const QUIET: Duration = Duration::from_secs(3);
const LONGEST_WAIT: Duration = Duration::from_secs(10);
/// Between two `merge-tree`s.
const MERGE_SPACING: Duration = Duration::from_millis(500);
/// Conflicted paths a forecast keeps.
const TOP: usize = 16;
/// Memo entries kept (commits and merges).
const MEMO: usize = 4_096;

/// What a merge would do.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Outcome {
    Clean,
    Conflicts {
        count: usize,
        paths: Vec<(Vec<u8>, Vec<String>)>,
        truncated: bool,
    },
    Unavailable(String),
}

impl Outcome {
    fn json(&self) -> Value {
        match self {
            Outcome::Clean => json!({"result": "clean"}),
            Outcome::Conflicts {
                count,
                paths,
                truncated,
            } => json!({
                "result": "conflicts",
                "count": count,
                "paths": paths.iter().map(|(path, kinds)| json!({
                    "path": String::from_utf8_lossy(path), "kinds": kinds})).collect::<Vec<_>>(),
                "truncated": truncated,
            }),
            Outcome::Unavailable(reason) => json!({"result": "unavailable", "reason": reason}),
        }
    }
}

/// A project's newest forecasts.
#[derive(Clone, Debug, Default)]
pub struct ProjectForecast {
    /// The coordination revision they were made for.
    pub revision: u64,
    pub computed_at: i64,
    /// The project's checked-out branch and its commit, when it has one.
    pub target: Option<(String, String)>,
    pub pairs: BTreeMap<(String, String), Outcome>,
    pub targets: BTreeMap<String, Outcome>,
}

/// One task of an order: its session and workspace.
#[derive(Clone, Debug)]
pub struct Task {
    pub session: String,
    pub workspace: PathBuf,
}

/// Forecast a project.
pub struct Order {
    pub project: String,
    pub revision: u64,
    pub identity: crate::repository_identity::Repository,
    /// Its code graph's folder.
    pub project_dir: PathBuf,
    pub tasks: Vec<Task>,
}

/// The forecast thread and what it found.
pub struct Forecasts {
    tx: mpsc::Sender<Order>,
    shared: Arc<Mutex<BTreeMap<String, ProjectForecast>>>,
}

impl Default for Forecasts {
    fn default() -> Self {
        Self::new()
    }
}

impl Forecasts {
    pub fn new() -> Self {
        let (tx, rx) = mpsc::channel::<Order>();
        let shared = Arc::new(Mutex::new(BTreeMap::new()));
        let published = shared.clone();
        std::thread::Builder::new()
            .name("forecast".into())
            .spawn(move || run(rx, published))
            .expect("the forecast thread starts");
        Forecasts { tx, shared }
    }

    pub fn order(&self, order: Order) {
        let _ = self.tx.send(order);
    }

    pub fn forget(&self, project: &str) {
        lock(&self.shared).remove(project);
    }

    /// What `project.coordination.read` adds to its reply.
    pub fn reader(&self) -> Reader {
        Reader(self.shared.clone())
    }
}

/// The forecasts, as the inspection lane reads them.
#[derive(Clone)]
pub struct Reader(Arc<Mutex<BTreeMap<String, ProjectForecast>>>);

impl Reader {
    /// Adds each live pair's `forecast` and each live task's `target_forecast`
    /// to a `project.coordination.read` reply (`pending` before the first),
    /// and `forecast: {revision, stale, computed_at, target_ref,
    /// target_commit}` (null before the first). `revision` is the project's
    /// coordination revision now: a forecast made for another is stale.
    pub fn annotate(&self, project: &str, reply: &mut Value, revision: Option<u64>) {
        let found = lock(&self.0).get(project).cloned();
        let pending = json!({"result": "pending"});
        if let Some(pairs) = reply["pairs"].as_array_mut() {
            for pair in pairs {
                if pair["live"] != true {
                    continue;
                }
                let key = (
                    pair["a"].as_str().unwrap_or_default().to_owned(),
                    pair["b"].as_str().unwrap_or_default().to_owned(),
                );
                pair["forecast"] = found
                    .as_ref()
                    .and_then(|f| f.pairs.get(&key))
                    .map_or(pending.clone(), Outcome::json);
            }
        }
        if let Some(tasks) = reply["tasks"].as_array_mut() {
            for task in tasks {
                if task["live"] != true {
                    continue;
                }
                let session = task["session"].as_str().unwrap_or_default();
                task["target_forecast"] = found
                    .as_ref()
                    .and_then(|f| f.targets.get(session))
                    .map_or(pending.clone(), Outcome::json);
            }
        }
        reply["forecast"] = match &found {
            None => Value::Null,
            Some(f) => json!({
                "revision": f.revision,
                "stale": revision.is_some_and(|r| r != f.revision),
                "computed_at": f.computed_at,
                "target_ref": f.target.as_ref().map(|t| &t.0),
                "target_commit": f.target.as_ref().map(|t| &t.1),
            }),
        };
    }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn run(rx: mpsc::Receiver<Order>, shared: Arc<Mutex<BTreeMap<String, ProjectForecast>>>) {
    let mut memo = Memo::default();
    loop {
        let Ok(first) = rx.recv() else { return };
        let mut due: BTreeMap<String, Order> = BTreeMap::new();
        due.insert(first.project.clone(), first);
        // A newer order replaces an older one; all wait for quiet.
        let started = Instant::now();
        let mut quiet_from = Instant::now();
        loop {
            let wait = (quiet_from + QUIET)
                .min(started + LONGEST_WAIT)
                .saturating_duration_since(Instant::now());
            if wait.is_zero() {
                break;
            }
            match rx.recv_timeout(wait) {
                Ok(order) => {
                    due.insert(order.project.clone(), order);
                    quiet_from = Instant::now();
                }
                Err(mpsc::RecvTimeoutError::Timeout) => break,
                Err(mpsc::RecvTimeoutError::Disconnected) => return,
            }
        }
        for (project, order) in due {
            let forecast = match forecast(&order, &mut memo) {
                Ok(forecast) => forecast,
                Err(error) => {
                    diag!("forecast: {project}: {error:#}");
                    continue;
                }
            };
            lock(&shared).insert(project, forecast);
        }
    }
}

#[derive(Default)]
struct Memo {
    /// (session, overlay digest, HEAD) → the task's commit, or why not.
    commits: HashMap<(String, String, String), Result<String, String>>,
    /// (ours, theirs) → what merging them gives.
    merges: HashMap<(String, String), Outcome>,
    last_merge: Option<Instant>,
}

impl Memo {
    fn bound(&mut self) {
        if self.commits.len() > MEMO {
            self.commits.clear();
        }
        if self.merges.len() > MEMO {
            self.merges.clear();
        }
    }
}

/// A live task as the code graph has it.
struct Live {
    session: String,
    workspace: PathBuf,
    digest: String,
    tracking_limited: bool,
    paths: Vec<Vec<u8>>,
    bytes: i64,
}

fn forecast(order: &Order, memo: &mut Memo) -> Result<ProjectForecast> {
    let deadline = Instant::now() + Duration::from_secs(60);
    order.identity.validate()?;
    let project = GitReader::until(order.identity.root(), deadline)?;
    let mut out = ProjectForecast {
        revision: order.revision,
        computed_at: crate::protocol::now(),
        ..Default::default()
    };
    // The pairs to forecast: live ones sharing a path or a dependency.
    let known: BTreeSet<String> = order.tasks.iter().map(|t| t.session.clone()).collect();
    let coordination = crate::codegraph::coordination::read(
        &order.project_dir,
        &known,
        crate::codegraph::coordination::DEFAULT_DEPTH,
    )?;
    let pairs: Vec<(String, String)> = coordination["pairs"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|p| p["live"] == true)
        .filter_map(|p| Some((p["a"].as_str()?.to_owned(), p["b"].as_str()?.to_owned())))
        .collect();
    let live = live_tasks(order, &known)?;
    let unavailable = |reason: &str, out: &mut ProjectForecast| {
        for task in &live {
            out.targets
                .insert(task.session.clone(), Outcome::Unavailable(reason.into()));
        }
        for pair in &pairs {
            out.pairs
                .insert(pair.clone(), Outcome::Unavailable(reason.into()));
        }
    };
    // Custom merge drivers run configured commands; Noon never runs them.
    if !project.config_names(r"^merge\..*\.driver$")?.is_empty() {
        unavailable("merge_driver_configured", &mut out);
        return Ok(out);
    }
    let target = match crate::integration::symbolic_head(&project)? {
        Some(name) if name.starts_with(b"refs/heads/") => {
            let name = String::from_utf8(name).context("A branch name that isn't UTF-8")?;
            crate::integration::commit(&project, &name)?.map(|commit| (name, commit))
        }
        _ => None,
    };
    out.target = target.clone();
    // Each live task's commit.
    let mut commits: BTreeMap<String, Result<String, String>> = BTreeMap::new();
    for task in &live {
        let commit = task_commit(order, task, memo, deadline);
        commits.insert(task.session.clone(), commit);
    }
    let merge = |ours: &str, theirs: &str, memo: &mut Memo| -> Outcome {
        let key = (ours.to_owned(), theirs.to_owned());
        if let Some(found) = memo.merges.get(&key) {
            return found.clone();
        }
        if let Some(last) = memo.last_merge {
            std::thread::sleep(MERGE_SPACING.saturating_sub(last.elapsed()));
        }
        memo.last_merge = Some(Instant::now());
        let outcome = match order
            .identity
            .validate()
            .and_then(|()| merge_tree(&project, ours, theirs))
        {
            // Two commits merge the same way every time.
            Ok(outcome) => {
                memo.merges.insert(key, outcome.clone());
                outcome
            }
            Err(error) => Outcome::Unavailable(format!("merge_failed: {error:#}")),
        };
        outcome
    };
    for (a, b) in &pairs {
        let outcome = match (commits.get(a), commits.get(b)) {
            (Some(Ok(ca)), Some(Ok(cb))) => merge(ca, cb, memo),
            (Some(Err(reason)), _) | (_, Some(Err(reason))) => Outcome::Unavailable(reason.clone()),
            _ => Outcome::Unavailable("not_live".into()),
        };
        out.pairs.insert((a.clone(), b.clone()), outcome);
    }
    for task in &live {
        let outcome = match (&target, commits.get(&task.session)) {
            (None, _) => Outcome::Unavailable("target_detached".into()),
            (_, Some(Err(reason))) => Outcome::Unavailable(reason.clone()),
            (Some((_, target)), Some(Ok(commit))) => merge(target, commit, memo),
            _ => Outcome::Unavailable("not_live".into()),
        };
        out.targets.insert(task.session.clone(), outcome);
    }
    memo.bound();
    order.identity.validate()?;
    Ok(out)
}

fn live_tasks(order: &Order, known: &BTreeSet<String>) -> Result<Vec<Live>> {
    let Some(store) = crate::codegraph::query::open(&order.project_dir)? else {
        return Ok(vec![]);
    };
    let workspaces: BTreeMap<&str, &Path> = order
        .tasks
        .iter()
        .map(|t| (t.session.as_str(), t.workspace.as_path()))
        .collect();
    let mut live = vec![];
    for session in store.sessions()? {
        let id = session.row.session.clone();
        if !session.row.live || !known.contains(&id) {
            continue;
        }
        let Some(workspace) = workspaces.get(id.as_str()) else {
            continue;
        };
        let bytes = store.overlay_bytes(&id)?;
        live.push(Live {
            paths: store.overlay_paths(&id)?,
            session: id,
            workspace: workspace.to_path_buf(),
            digest: session.overlay_digest.clone(),
            tracking_limited: session.row.tracking_limited,
            bytes,
        });
    }
    Ok(live)
}

/// A fixed identity and date: the same state is the same commit.
fn identity_env() -> [(&'static str, &'static OsStr); 6] {
    [
        ("GIT_AUTHOR_NAME", OsStr::new("Noon forecast")),
        ("GIT_AUTHOR_EMAIL", OsStr::new("forecast@noon.invalid")),
        ("GIT_AUTHOR_DATE", OsStr::new("1700000000 +0000")),
        ("GIT_COMMITTER_NAME", OsStr::new("Noon forecast")),
        ("GIT_COMMITTER_EMAIL", OsStr::new("forecast@noon.invalid")),
        ("GIT_COMMITTER_DATE", OsStr::new("1700000000 +0000")),
    ]
}

fn task_commit(
    order: &Order,
    task: &Live,
    memo: &mut Memo,
    deadline: Instant,
) -> Result<String, String> {
    if task.tracking_limited {
        return Err("tracking_limited".into());
    }
    if task.paths.len() > MAX_PATHS {
        return Err("too_many_changes".into());
    }
    if task.bytes > MAX_BYTES {
        return Err("too_large".into());
    }
    let git = GitReader::until(&task.workspace, deadline).map_err(|_| "workspace_unavailable")?;
    let head = git
        .bytes(&["rev-parse", "--verify", "-q", "HEAD^{commit}"])
        .ok()
        .and_then(|b| String::from_utf8(b).ok())
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .ok_or("head_missing")?;
    let key = (task.session.clone(), task.digest.clone(), head.clone());
    if let Some(found) = memo.commits.get(&key) {
        return found.clone();
    }
    let commit = build_commit(order, &git, task, &head).map_err(|error| {
        let message = format!("{error:#}");
        if message.starts_with("filtered_content") {
            "filtered_content".to_owned()
        } else {
            format!("commit_failed: {message}")
        }
    });
    // A refusal follows from the state and stays; a failure (a timeout, a
    // file moving under it) is tried again with the next order.
    if commit
        .as_ref()
        .map_or_else(|reason| reason == "filtered_content", |_| true)
    {
        memo.commits.insert(key, commit.clone());
    }
    commit
}

fn build_commit(order: &Order, git: &GitReader, task: &Live, head: &str) -> Result<String> {
    let mut joined = Vec::new();
    for path in &task.paths {
        joined.extend_from_slice(path);
        joined.push(0);
    }
    // The preflight's refusal: a file Git would filter isn't hashed as it is.
    if !task.paths.is_empty() && git.paths_use_disabled_filter(joined.clone(), None)? {
        bail!("filtered_content");
    }
    let folder = tempfile::Builder::new()
        .prefix("noon-forecast-")
        .tempdir()?;
    let index = folder.path().join("index");
    let mut env: Vec<(&str, &OsStr)> = vec![("GIT_INDEX_FILE", index.as_os_str())];
    env.extend(identity_env());
    let run = |args: &[&str], input: Option<Vec<u8>>| -> Result<Vec<u8>> {
        let (code, output, truncated) = git.run_with(args, 4096, input, &env)?;
        if code != 0 || truncated {
            bail!("git {} failed", args.first().copied().unwrap_or_default());
        }
        Ok(output)
    };
    run(&["read-tree", head], None)?;
    if !task.paths.is_empty() {
        run(
            &["update-index", "--add", "--remove", "-z", "--stdin"],
            Some(joined),
        )?;
    }
    let tree = String::from_utf8(run(&["write-tree"], None)?)?
        .trim()
        .to_owned();
    // Objects are written; the binding is checked at that boundary too.
    order.identity.validate()?;
    let commit = String::from_utf8(run(
        &["commit-tree", &tree, "-p", head, "-m", "Noon forecast"],
        None,
    )?)?
    .trim()
    .to_owned();
    if !matches!(commit.len(), 40 | 64) || !commit.bytes().all(|b| b.is_ascii_hexdigit()) {
        bail!("Unexpected commit");
    }
    Ok(commit)
}

fn merge_tree(project: &GitReader, ours: &str, theirs: &str) -> Result<Outcome> {
    let (code, raw, truncated) = project.run_with(
        &[
            "-c",
            "merge.renormalize=false",
            "merge-tree",
            "--write-tree",
            "--name-only",
            "-z",
            "--messages",
            ours,
            theirs,
        ],
        crate::integration::MERGE_OUTPUT_LIMIT,
        None,
        &identity_env(),
    )?;
    let parsed = crate::integration::parse(&raw, truncated)?;
    Ok(if code == 0 {
        Outcome::Clean
    } else {
        Outcome::Conflicts {
            count: parsed.entries.len(),
            truncated: parsed.truncated || parsed.entries.len() > TOP,
            paths: parsed.entries.into_iter().take(TOP).collect(),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn reply() -> Value {
        json!({"tasks": [{"session": "a", "live": true}, {"session": "b", "live": true}, {"session": "c", "live": false}],
               "pairs": [{"a": "a", "b": "b", "live": true}, {"a": "a", "b": "c", "live": false}]})
    }

    #[test]
    fn a_reply_says_pending_before_the_first_forecast_and_stale_after_a_change() {
        let shared = Arc::new(Mutex::new(BTreeMap::new()));
        let reader = Reader(shared.clone());
        let mut value = reply();
        reader.annotate("p", &mut value, Some(3));
        assert_eq!(value["pairs"][0]["forecast"], json!({"result": "pending"}));
        assert_eq!(
            value["tasks"][0]["target_forecast"],
            json!({"result": "pending"})
        );
        assert!(
            value["pairs"][1].get("forecast").is_none(),
            "an ended pair isn't forecast"
        );
        assert!(value["tasks"][2].get("target_forecast").is_none());
        assert_eq!(value["forecast"], Value::Null);
        let mut forecast = ProjectForecast {
            revision: 3,
            computed_at: 7,
            target: Some(("refs/heads/main".into(), "abc".into())),
            ..Default::default()
        };
        forecast.pairs.insert(
            ("a".into(), "b".into()),
            Outcome::Conflicts {
                count: 1,
                paths: vec![(b"x".to_vec(), vec!["content".into()])],
                truncated: false,
            },
        );
        forecast.targets.insert("a".into(), Outcome::Clean);
        forecast
            .targets
            .insert("b".into(), Outcome::Unavailable("filtered_content".into()));
        lock(&shared).insert("p".into(), forecast);
        let mut value = reply();
        reader.annotate("p", &mut value, Some(3));
        assert_eq!(
            value["pairs"][0]["forecast"],
            json!({"result": "conflicts", "count": 1, "paths": [{"path": "x", "kinds": ["content"]}], "truncated": false})
        );
        assert_eq!(
            value["tasks"][0]["target_forecast"],
            json!({"result": "clean"})
        );
        assert_eq!(
            value["tasks"][1]["target_forecast"],
            json!({"result": "unavailable", "reason": "filtered_content"})
        );
        assert_eq!(
            value["forecast"],
            json!({"revision": 3, "stale": false, "computed_at": 7, "target_ref": "refs/heads/main", "target_commit": "abc"})
        );
        // The overlays moved since: the same forecast, stale.
        let mut value = reply();
        reader.annotate("p", &mut value, Some(4));
        assert_eq!(value["forecast"]["stale"], true);
    }
}
