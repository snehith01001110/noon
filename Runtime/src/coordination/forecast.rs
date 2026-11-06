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
//! A task's commit is built afresh each time (CO3 review: the overlay lags the
//! worktree, and some changes keep its digest). Merges are memoized by their
//! two commits, which name their content, and at most two `merge-tree`s run a
//! second.
//!
//! CO3 review: everything a forecast writes goes to a private object store in
//! the runtime's data folder (`GIT_OBJECT_DIRECTORY`), with the repository's
//! own as an alternate. The user's repository never grows. The store goes
//! with the memo, past `MAX_WRITTEN` bytes, and at start. A private index
//! writes no shared index or cache (`core.splitIndex`, `core.untrackedCache`
//! and `index.sparse` off).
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
/// Memo entries kept (merges).
const MEMO: usize = 4_096;
/// Bytes hashed into a project's private store before it is wiped.
const MAX_WRITTEN: i64 = 1024 * 1024 * 1024;
/// The private index's settings: nothing written beside the repository's.
const INDEX_SETTINGS: [&str; 6] = [
    "-c",
    "core.splitIndex=false",
    "-c",
    "core.untrackedCache=false",
    "-c",
    "index.sparse=false",
];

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

/// AC1: the project's forecasts as a file beside its code graph, for the
/// agents' facts (hook commands and the MCP server run apart from the
/// runtime and can't ask it).
pub const FILE: &str = "forecast.json";
/// The file stays under this: conflict paths go first, then pairs.
pub const FILE_BYTES: usize = 64 * 1024;

/// `forecast.json`: `{serial, revision, computed_at, target: {ref, commit} |
/// null, pairs: [{a, b, result, count?, paths?: [{path, kinds}], reason?}],
/// targets: [{session, result, count?, reason?}], truncated}`.
pub fn file_json(forecast: &ProjectForecast) -> Value {
    fn outcome(outcome: &Outcome, paths: bool) -> Value {
        match outcome {
            Outcome::Clean => json!({"result": "clean"}),
            Outcome::Conflicts {
                count,
                paths: found,
                ..
            } => {
                let mut value = json!({"result": "conflicts", "count": count});
                if paths {
                    value["paths"] = found
                        .iter()
                        .take(TOP)
                        .map(|(path, kinds)| {
                            json!({"path": String::from_utf8_lossy(path), "kinds": kinds})
                        })
                        .collect();
                }
                value
            }
            Outcome::Unavailable(reason) => json!({"result": "unavailable", "reason": reason}),
        }
    }
    let build = |paths: bool, pairs: usize, truncated: bool| {
        json!({
            "serial": forecast.serial,
            "revision": forecast.revision,
            "computed_at": forecast.computed_at,
            "target": forecast.target.as_ref().map(|(r, c)| json!({"ref": r, "commit": c})),
            "pairs": forecast.pairs.iter().take(pairs).map(|((a, b), o)| {
                let mut value = outcome(o, paths);
                value["a"] = json!(a);
                value["b"] = json!(b);
                value
            }).collect::<Vec<_>>(),
            "targets": forecast.targets.iter().map(|(session, o)| {
                let mut value = outcome(o, false);
                value["session"] = json!(session);
                value
            }).collect::<Vec<_>>(),
            "truncated": truncated,
        })
    };
    let size = |value: &Value| serde_json::to_vec(value).map_or(usize::MAX, |b| b.len());
    let mut value = build(true, usize::MAX, false);
    if size(&value) <= FILE_BYTES {
        return value;
    }
    let mut pairs = forecast.pairs.len();
    value = build(false, pairs, true);
    while size(&value) > FILE_BYTES && pairs > 0 {
        pairs /= 2;
        value = build(false, pairs, true);
    }
    value
}

/// AC1: a `forecast.json` read back (by the agents' facts): its outcomes, with
/// the conflict paths it kept. `None` for anything that isn't one.
pub fn from_file_json(value: &Value) -> Option<ProjectForecast> {
    fn outcome(value: &Value) -> Option<Outcome> {
        Some(match value["result"].as_str()? {
            "clean" => Outcome::Clean,
            "conflicts" => Outcome::Conflicts {
                count: value["count"].as_u64().unwrap_or(1) as usize,
                paths: value["paths"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|p| {
                        let kinds = p["kinds"]
                            .as_array()?
                            .iter()
                            .filter_map(|k| k.as_str().map(str::to_owned))
                            .collect();
                        Some((p["path"].as_str()?.as_bytes().to_vec(), kinds))
                    })
                    .collect(),
                truncated: value.get("paths").is_none(),
            },
            "unavailable" => {
                Outcome::Unavailable(value["reason"].as_str().unwrap_or("").to_owned())
            }
            _ => return None,
        })
    }
    let mut forecast = ProjectForecast {
        revision: value["revision"].as_u64()?,
        serial: value["serial"].as_u64()?,
        computed_at: value["computed_at"].as_i64()?,
        target: value["target"]["ref"]
            .as_str()
            .zip(value["target"]["commit"].as_str())
            .map(|(r, c)| (r.to_owned(), c.to_owned())),
        ..Default::default()
    };
    for pair in value["pairs"].as_array()? {
        let key = (
            pair["a"].as_str()?.to_owned(),
            pair["b"].as_str()?.to_owned(),
        );
        forecast.pairs.insert(key, outcome(pair)?);
    }
    for target in value["targets"].as_array()? {
        forecast
            .targets
            .insert(target["session"].as_str()?.to_owned(), outcome(target)?);
    }
    Some(forecast)
}

/// Writes `forecast.json` in the project's folder (a temporary file renamed
/// over it); a project without a folder has nothing to write to.
fn write_file(project_dir: &Path, value: &Value) -> Result<()> {
    use std::io::Write as _;
    use std::os::unix::fs::OpenOptionsExt as _;
    if !project_dir.is_dir() {
        return Ok(());
    }
    let temporary = project_dir.join(format!("{FILE}.tmp"));
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(&temporary)
        .with_context(|| format!("write {}", temporary.display()))?;
    file.write_all(&serde_json::to_vec(value)?)?;
    drop(file);
    std::fs::rename(&temporary, project_dir.join(FILE))
        .with_context(|| format!("publish {FILE}"))?;
    Ok(())
}

/// A project's newest forecasts.
#[derive(Clone, Debug, Default)]
pub struct ProjectForecast {
    /// The coordination revision they were made for.
    pub revision: u64,
    /// CO5 review: how many times this project's forecasts changed (a new
    /// revision, or a different outcome), so a reader reads them again.
    pub serial: u64,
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
    /// CO3 review: projects removed since their last order; a forecast that
    /// was running for one isn't published.
    forgotten: Arc<Mutex<BTreeSet<String>>>,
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
        let forgotten = Arc::new(Mutex::new(BTreeSet::new()));
        let (published, skipped) = (shared.clone(), forgotten.clone());
        std::thread::Builder::new()
            .name("forecast".into())
            .spawn(move || run(rx, published, skipped))
            .expect("the forecast thread starts");
        Forecasts {
            tx,
            shared,
            forgotten,
        }
    }

    pub fn order(&self, order: Order) {
        lock(&self.forgotten).remove(&order.project);
        let _ = self.tx.send(order);
    }

    pub fn forget(&self, project: &str) {
        lock(&self.forgotten).insert(project.to_owned());
        lock(&self.shared).remove(project);
    }

    /// Each forecast project's `serial`, for `activity.read`'s `coordination`.
    pub fn serials(&self) -> BTreeMap<String, u64> {
        lock(&self.shared)
            .iter()
            .map(|(p, f)| (p.clone(), f.serial))
            .collect()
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
        // TR1: the cut pairs of running tasks carry theirs too, the outcome
        // only (a conflict's paths are for the listed pairs).
        if let Some(pairs) = reply["unlisted_live"].as_array_mut() {
            for pair in pairs {
                let key = (
                    pair["a"].as_str().unwrap_or_default().to_owned(),
                    pair["b"].as_str().unwrap_or_default().to_owned(),
                );
                pair["forecast"] = match found.as_ref().and_then(|f| f.pairs.get(&key)) {
                    Some(Outcome::Conflicts { count, .. }) => {
                        json!({"result": "conflicts", "count": count, "paths": [], "truncated": true})
                    }
                    Some(outcome) => outcome.json(),
                    None => pending.clone(),
                };
            }
        }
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
        // CO7: the order to merge the running tasks in, from these forecasts
        // (CO7 review: only the reply's live tasks; ended ones aren't
        // forecast again, so their last forecasts would freeze it).
        let live: BTreeSet<String> = reply["tasks"]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|t| t["live"] == true)
            .filter_map(|t| t["session"].as_str().map(str::to_owned))
            .collect();
        if let Some(order) = found.as_ref().and_then(|f| merge_order_of(f, &live)) {
            reply["merge_order"] = order.json();
        }
    }
}

/// CO7: an order to merge a project's live tasks into its branch. Under the
/// pairwise forecasts no order changes the conflicts in all; what an
/// order can do is merge as many tasks as it can before the first. `first`:
/// the largest set of tasks that merge cleanly into the branch and with each
/// other (in session order among equals). `then`: the others, each with the
/// fewest conflicts with the branch and with what was merged before it, and
/// those conflicts. `unknown`: tasks whose forecast is pending or unavailable.
/// What one task would conflict with: a task, or the branch (None), and the
/// files (0: a pair that couldn't be forecast, which may conflict).
pub type Conflicts = Vec<(Option<String>, usize)>;

#[derive(Debug, PartialEq, Eq)]
pub struct MergeOrder {
    pub first: Vec<String>,
    pub then: Vec<(String, Conflicts)>,
    pub unknown: Vec<String>,
}

impl MergeOrder {
    fn json(&self) -> Value {
        json!({
            "first": self.first,
            "then": self.then.iter().map(|(session, conflicts)| json!({
                "session": session,
                "conflicts": conflicts.iter().map(|(with, count)| if *count == 0 {
                    json!({"with": with, "count": 0, "unknown": true})
                } else {
                    json!({"with": with, "count": count})
                }).collect::<Vec<_>>(),
            })).collect::<Vec<_>>(),
            "unknown": self.unknown,
        })
    }
}

/// Tasks searched for the clean set exactly; past it, greedily.
const EXACT_ORDER: usize = 12;

/// CO7: the merge order of `live`'s tasks from `forecast`: a live task with
/// no forecast yet, or an unavailable one, is `unknown`. None for fewer than
/// two tasks with a forecast into the branch.
pub fn merge_order_of(forecast: &ProjectForecast, live: &BTreeSet<String>) -> Option<MergeOrder> {
    let mut known = Vec::new();
    let mut unknown = Vec::new();
    for session in live {
        match forecast.targets.get(session) {
            Some(Outcome::Clean | Outcome::Conflicts { .. }) => known.push(session.clone()),
            _ => unknown.push(session.clone()),
        }
    }
    if known.len() < 2 {
        return None;
    }
    // A cut-off listing can say 0 files: at least one.
    let target = |s: &str| match forecast.targets.get(s) {
        Some(Outcome::Conflicts { count, .. }) => Some((*count).max(1)),
        _ => None,
    };
    // How two tasks merge with each other: files in conflict, 0, or unknown.
    let pair = |a: &str, b: &str| -> Option<usize> {
        let key = if a < b {
            (a.to_owned(), b.to_owned())
        } else {
            (b.to_owned(), a.to_owned())
        };
        match forecast.pairs.get(&key) {
            None | Some(Outcome::Clean) => Some(0),
            Some(Outcome::Conflicts { count, .. }) => Some((*count).max(1)),
            Some(Outcome::Unavailable(_)) => None,
        }
    };
    let clean: Vec<&String> = known.iter().filter(|s| target(s).is_none()).collect();
    let together = |set: &[&String]| {
        set.iter()
            .enumerate()
            .all(|(i, a)| set[i + 1..].iter().all(|b| pair(a, b) == Some(0)))
    };
    let first: Vec<String> = if clean.len() <= EXACT_ORDER {
        // The largest clean subset, the earliest in session order among equals.
        let mut best: Vec<&String> = Vec::new();
        for mask in 1u32..(1 << clean.len()) {
            let set: Vec<&String> = (0..clean.len())
                .filter(|i| mask & (1 << i) != 0)
                .map(|i| clean[i])
                .collect();
            if (set.len() > best.len() || (set.len() == best.len() && set < best)) && together(&set)
            {
                best = set;
            }
        }
        best.into_iter().cloned().collect()
    } else {
        let mut set: Vec<&String> = Vec::new();
        for candidate in &clean {
            if set.iter().all(|s| pair(s, candidate) == Some(0)) {
                set.push(candidate);
            }
        }
        set.into_iter().cloned().collect()
    };
    let mut merged: Vec<String> = first.clone();
    let mut rest: Vec<String> = known
        .iter()
        .filter(|s| !first.contains(s))
        .cloned()
        .collect();
    let mut then = Vec::new();
    while !rest.is_empty() {
        let cost = |s: &str| -> (usize, Conflicts) {
            let mut conflicts = Vec::new();
            if let Some(n) = target(s) {
                conflicts.push((None, n));
            }
            let mut total = conflicts.iter().map(|(_, n)| n).sum::<usize>();
            for m in &merged {
                match pair(s, m) {
                    Some(0) => {}
                    Some(n) => {
                        conflicts.push((Some(m.clone()), n));
                        total += n;
                    }
                    // A pair that couldn't be forecast may conflict: weighed
                    // as one file, said as unknown (0).
                    None => {
                        conflicts.push((Some(m.clone()), 0));
                        total += 1;
                    }
                }
            }
            (total, conflicts)
        };
        let (index, (_, conflicts)) = rest
            .iter()
            .enumerate()
            .map(|(i, s)| (i, cost(s)))
            .min_by(|(i, a), (j, b)| a.0.cmp(&b.0).then(i.cmp(j)))
            .expect("not empty");
        let session = rest.remove(index);
        merged.push(session.clone());
        then.push((session, conflicts));
    }
    Some(MergeOrder {
        first,
        then,
        unknown,
    })
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn run(
    rx: mpsc::Receiver<Order>,
    shared: Arc<Mutex<BTreeMap<String, ProjectForecast>>>,
    forgotten: Arc<Mutex<BTreeSet<String>>>,
) {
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
            // Removed while it waited: nothing is made for it.
            if lock(&forgotten).contains(&project) {
                continue;
            }
            let mut forecast = match forecast(&order, &mut memo) {
                Ok(forecast) => forecast,
                Err(error) => {
                    diag!("forecast: {project}: {error:#}");
                    continue;
                }
            };
            if lock(&forgotten).contains(&project) {
                continue;
            }
            // The serial moves only when what a reader sees does.
            let mut published = lock(&shared);
            let previous = published.get(&project);
            let same = previous.is_some_and(|p| {
                p.revision == forecast.revision
                    && p.target == forecast.target
                    && p.pairs == forecast.pairs
                    && p.targets == forecast.targets
            });
            forecast.serial = previous.map_or(1, |p| p.serial + u64::from(!same));
            if same {
                // Keep when it was first made.
                forecast.computed_at = previous.map_or(forecast.computed_at, |p| p.computed_at);
            }
            // AC1: the agents' copy, written outside the lock when it moved.
            let file = (!same).then(|| file_json(&forecast));
            published.insert(project.clone(), forecast);
            drop(published);
            if let Some(file) = file {
                if let Err(error) = write_file(&order.project_dir, &file) {
                    diag!("forecast: {project}: {error:#}");
                }
            }
        }
    }
}

#[derive(Default)]
struct Memo {
    /// (ours, theirs) → what merging them gives (commits name their content).
    merges: HashMap<(String, String), Outcome>,
    last_merge: Option<Instant>,
    /// Each project's private store, and the bytes hashed into it since this
    /// thread made it afresh.
    written: HashMap<PathBuf, i64>,
}

impl Memo {
    /// The memo and the private stores go together: a merge remembered names
    /// commits only a store holds.
    fn bound(&mut self) {
        if self.merges.len() > MEMO || self.written.values().any(|w| *w > MAX_WRITTEN) {
            self.merges.clear();
            for store in self.written.keys() {
                let _ = std::fs::remove_dir_all(store);
            }
            self.written.clear();
        }
    }

    /// `project_dir`'s private store, made afresh the first time this thread
    /// uses it (what a previous runtime left goes).
    fn store(&mut self, project_dir: &Path) -> Result<PathBuf> {
        let objects = project_dir.join("forecast").join("objects");
        if !self.written.contains_key(&objects) {
            // Private indexes a crash left go too.
            let _ = std::fs::remove_dir_all(project_dir.join("forecast"));
            self.written.insert(objects.clone(), 0);
        }
        std::fs::create_dir_all(objects.join("info"))?;
        std::fs::create_dir_all(objects.join("pack"))?;
        Ok(objects)
    }
}

/// Where a forecast's Git writes and reads objects: the private store, with
/// the repository's own as an alternate.
struct Objects {
    private: PathBuf,
    /// The repository's objects, as `GIT_ALTERNATE_OBJECT_DIRECTORIES` takes
    /// them: C-quoted when needed, as the variable is split at `:` (a folder
    /// named "a/b" in Finder holds one).
    repository: std::ffi::OsString,
}

impl Objects {
    fn new(private: PathBuf, repository: &Path) -> Self {
        let raw = repository.as_os_str();
        let repository = match raw.to_str() {
            Some(path) if path.contains([':', '"', '\\']) => {
                format!("\"{}\"", path.replace('\\', "\\\\").replace('"', "\\\"")).into()
            }
            _ => raw.to_owned(),
        };
        Objects {
            private,
            repository,
        }
    }

    fn env(&self) -> [(&'static str, &OsStr); 2] {
        [
            ("GIT_OBJECT_DIRECTORY", self.private.as_os_str()),
            (
                "GIT_ALTERNATE_OBJECT_DIRECTORIES",
                self.repository.as_os_str(),
            ),
        ]
    }
}

/// A live task as the code graph has it.
struct Live {
    session: String,
    workspace: PathBuf,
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
        false,
    )?;
    let mut pairs: Vec<(String, String)> = coordination["pairs"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|p| p["live"] == true)
        .filter_map(|p| Some((p["a"].as_str()?.to_owned(), p["b"].as_str()?.to_owned())))
        .collect();
    // TR1: and those the reply's cut left out, so the merge order never takes
    // an unforecast pair for a clean one.
    pairs.extend(
        coordination["unlisted_live"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|p| Some((p["a"].as_str()?.to_owned(), p["b"].as_str()?.to_owned()))),
    );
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
    // CO3 review: a partial clone can fetch a missing object on its own, with
    // credentials, on Git without `GIT_NO_LAZY_FETCH` (before 2.44).
    if !project
        .config_names(r"^(extensions\.partialclone|remote\..*\.promisor)$")?
        .is_empty()
    {
        unavailable("partial_clone", &mut out);
        return Ok(out);
    }
    let objects = Objects::new(
        memo.store(&order.project_dir)?,
        &order.identity.common().join("objects"),
    );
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
        let commit = task_commit(order, task, &objects, deadline);
        if commit.is_ok() {
            *memo.written.entry(objects.private.clone()).or_default() += task.bytes;
        }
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
            .and_then(|()| merge_tree(&project, &objects, ours, theirs))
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
    objects: &Objects,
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
    // CO3 review: the workspace is still this repository's (a repointed `.git`
    // would send objects elsewhere).
    crate::review::verify_identity(&git, order.identity.common())
        .map_err(|_| "workspace_unavailable")?;
    let head = git
        .bytes(&["rev-parse", "--verify", "-q", "HEAD^{commit}"])
        .ok()
        .and_then(|b| String::from_utf8(b).ok())
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .ok_or("head_missing")?;
    build_commit(order, &git, task, &head, objects).map_err(|error| {
        let message = format!("{error:#}");
        if message.starts_with("filtered_content") || message.starts_with("too_many_changes") {
            message.split(':').next().unwrap_or_default().to_owned()
        } else {
            format!("commit_failed: {message}")
        }
    })
}

fn build_commit(
    order: &Order,
    git: &GitReader,
    task: &Live,
    head: &str,
    objects: &Objects,
) -> Result<String> {
    // The overlay's paths (against the base), and what differs from HEAD in
    // the worktree (CO3 review: a change back to the base, like an uncommitted
    // revert of a committed change, isn't in the overlay).
    let mut paths: BTreeSet<Vec<u8>> = task.paths.iter().cloned().collect();
    // Plumbing (CO3 repair's review): porcelain `diff` refreshes the agent's
    // index for a stat-dirty file, writing it under its `index.lock`.
    // `diff-index` reads it only; a stat-dirty file is one more path hashed.
    // Submodules aren't entered (their own config would run there).
    let (_, differing, truncated) = git.run_with(
        &[
            "diff-index",
            "--name-only",
            "-z",
            "--no-renames",
            "--ignore-submodules=all",
            "HEAD",
            "--",
        ],
        8 * 1024 * 1024,
        None,
        &[],
    )?;
    if truncated {
        bail!("too_many_changes");
    }
    paths.extend(
        differing
            .split(|b| *b == 0)
            .filter(|p| !p.is_empty())
            .map(<[u8]>::to_vec),
    );
    if paths.len() > MAX_PATHS {
        bail!("too_many_changes");
    }
    let mut joined = Vec::new();
    for path in &paths {
        joined.extend_from_slice(path);
        joined.push(0);
    }
    // The preflight's refusal: a file Git would filter isn't hashed as it is.
    if !paths.is_empty() && git.paths_use_disabled_filter(joined.clone(), None)? {
        bail!("filtered_content");
    }
    // The index beside the private store, not in the system's temporary folder.
    let folder = tempfile::Builder::new()
        .prefix("noon-forecast-")
        .tempdir_in(objects.private.parent().unwrap_or(&objects.private))?;
    let index = folder.path().join("index");
    let mut env: Vec<(&str, &OsStr)> = vec![("GIT_INDEX_FILE", index.as_os_str())];
    env.extend(objects.env());
    env.extend(identity_env());
    let run = |args: &[&str], input: Option<Vec<u8>>| -> Result<Vec<u8>> {
        let full: Vec<&str> = INDEX_SETTINGS
            .iter()
            .copied()
            .chain(args.iter().copied())
            .collect();
        let (code, output, truncated) = git.run_with(&full, 4096, input, &env)?;
        if code != 0 || truncated {
            bail!("git {} failed", args.first().copied().unwrap_or_default());
        }
        Ok(output)
    };
    run(&["read-tree", head], None)?;
    if !paths.is_empty() {
        // `--replace`: a file where a folder was, or the other way round.
        run(
            &[
                "update-index",
                "--add",
                "--remove",
                "--replace",
                "-z",
                "--stdin",
            ],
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

fn merge_tree(project: &GitReader, objects: &Objects, ours: &str, theirs: &str) -> Result<Outcome> {
    let mut env: Vec<(&str, &OsStr)> = objects.env().to_vec();
    env.extend(identity_env());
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
        &env,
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

    #[test]
    fn a_repository_path_with_a_colon_is_quoted_for_the_alternates() {
        let plain = Objects::new(PathBuf::from("/p"), Path::new("/r/objects"));
        assert_eq!(plain.repository, "/r/objects");
        let colon = Objects::new(PathBuf::from("/p"), Path::new("/a:b/objects"));
        assert_eq!(colon.repository, "\"/a:b/objects\"");
        let quote = Objects::new(PathBuf::from("/p"), Path::new("/a\"b\\c/objects"));
        assert_eq!(quote.repository, "\"/a\\\"b\\\\c/objects\"");
    }

    fn conflicts(n: usize) -> Outcome {
        Outcome::Conflicts {
            count: n,
            paths: vec![],
            truncated: false,
        }
    }

    #[test]
    fn the_largest_clean_set_merges_first_then_the_others_by_fewest_conflicts() {
        // A and B conflict; C is clean with both; D conflicts with the branch;
        // E's forecast is unavailable; F runs with no forecast yet.
        let mut f = ProjectForecast::default();
        for s in ["a", "b", "c"] {
            f.targets.insert(s.into(), Outcome::Clean);
        }
        f.targets.insert("d".into(), conflicts(2));
        f.targets
            .insert("e".into(), Outcome::Unavailable("too_large".into()));
        f.pairs.insert(("a".into(), "b".into()), conflicts(1));
        f.pairs.insert(("b".into(), "d".into()), conflicts(3));
        f.pairs.insert(("a".into(), "c".into()), Outcome::Clean);
        let live: BTreeSet<String> = ["a", "b", "c", "d", "e", "f"].map(String::from).into();
        let order = merge_order_of(&f, &live).unwrap();
        assert_eq!(order.first, ["a", "c"]);
        // B conflicts with A only (1); D with the branch (2), not A or C.
        assert_eq!(
            order.then,
            [
                ("b".to_owned(), vec![(Some("a".to_owned()), 1)]),
                ("d".to_owned(), vec![(None, 2), (Some("b".to_owned()), 3)]),
            ]
        );
        assert_eq!(order.unknown, ["e", "f"]);
        let value = order.json();
        assert_eq!(
            value["then"][1]["conflicts"][0],
            json!({"with": null, "count": 2})
        );
        // One task: no order.
        let mut one = ProjectForecast::default();
        one.targets.insert("a".into(), Outcome::Clean);
        assert!(merge_order_of(&one, &["a".to_owned()].into()).is_none());
        // Ended tasks aren't ordered (CO7 review): only A and C run.
        let running: BTreeSet<String> = ["a", "c"].map(String::from).into();
        let order = merge_order_of(&f, &running).unwrap();
        assert_eq!(order.first, ["a", "c"]);
        assert!(order.then.is_empty() && order.unknown.is_empty());
    }

    #[test]
    fn an_unknown_pair_keeps_two_tasks_apart() {
        let mut f = ProjectForecast::default();
        f.targets.insert("a".into(), Outcome::Clean);
        f.targets.insert("b".into(), Outcome::Clean);
        f.pairs.insert(
            ("a".into(), "b".into()),
            Outcome::Unavailable("filtered_content".into()),
        );
        let live: BTreeSet<String> = f.targets.keys().cloned().collect();
        let order = merge_order_of(&f, &live).unwrap();
        assert_eq!(order.first, ["a"]);
        // Said as unknown (0), weighed as one.
        assert_eq!(
            order.then,
            [("b".to_owned(), vec![(Some("a".to_owned()), 0)])]
        );
        assert_eq!(
            order.json()["then"][0]["conflicts"][0],
            json!({"with": "a", "count": 0, "unknown": true})
        );
    }

    #[test]
    fn a_reply_whose_tasks_ended_gets_no_merge_order() {
        let shared = Arc::new(Mutex::new(BTreeMap::new()));
        let mut f = ProjectForecast::default();
        f.targets.insert("a".into(), Outcome::Clean);
        f.targets.insert("b".into(), Outcome::Clean);
        lock(&shared).insert("p".into(), f);
        let reader = Reader(shared);
        let mut ended = json!({"tasks": [{"session": "a", "live": false}, {"session": "b", "live": false}], "pairs": []});
        reader.annotate("p", &mut ended, Some(0));
        assert!(ended.get("merge_order").is_none(), "{ended}");
        let mut running = json!({"tasks": [{"session": "a", "live": true}, {"session": "b", "live": true}], "pairs": []});
        reader.annotate("p", &mut running, Some(0));
        assert_eq!(running["merge_order"]["first"], json!(["a", "b"]));
    }
}
