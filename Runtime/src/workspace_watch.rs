//! AM4: provider-independent workspace writes. While a task's agent runs, a
//! native watcher on its workspace turns every write to an existing regular file,
//! by any program (an agent's tools, a shell command, a formatter), into a
//! `workspace_watch / edit / write` observation carrying the file's identity,
//! whatever the task's integration. Hooks still say what an agent read or asked;
//! this only says that a file was written. It is a partial observation, not an
//! audit: whoever writes counts, and reads are never seen.
//!
//! Paths are filtered like the systems map's watcher (`architecture::watch`):
//! never `.git`, nothing inside a nested repository, and nothing the repository's
//! own ignore rules ignore (`git check-ignore`, repository-local rules only). A
//! batch Git could not classify is dropped, so no unverified edit is ever
//! reported. Writes are coalesced per file within a window, and at most
//! [`RATE_LIMIT`] edits are reported per rolling second; gaps and availability
//! are reported like the Git observers'. The watcher never writes to the
//! workspace.
use crate::architecture::watch::{
    below_any, classify_within, file_name, nested_root, query, retire_watcher, under,
    under_ignored, Places, MAX_IGNORED_DIRS,
};
use crate::git_activity::Metadata;
use notify::event::ModifyKind;
use notify::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher as _};
use std::collections::{BTreeSet, HashMap, VecDeque};
use std::ffi::OsStr;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, SyncSender, TrySendError};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

pub const SOURCE: &str = "workspace_watch";
/// Writes within this window form one batch: a file saved every 50 ms yields
/// one edit per window.
pub const DEBOUNCE: Duration = Duration::from_millis(250);
/// Edits reported per rolling second; the rest of a burst becomes a gap.
pub const RATE_LIMIT: usize = 16;
const RATE_WINDOW: Duration = Duration::from_secs(1);
/// Paths waiting for a batch; past it the burst is a tracking gap.
const MAX_PENDING: usize = 1024;
const MAX_CACHE: usize = 16_384;
const CLASSIFY_DEADLINE: Duration = Duration::from_secs(2);
/// Observations waiting for the supervisor; a full queue is queue pressure.
const QUEUE: usize = 256;
const POLL_INTERVAL: Duration = Duration::from_millis(50);
const POLL_EVENTS: usize = 16;

/// Debug-only overrides for the live tests.
fn tuning(name: &str, default: u64) -> u64 {
    #[cfg(debug_assertions)]
    if let Some(value) = std::env::var(name).ok().and_then(|v| v.parse::<u64>().ok()) {
        return value.max(1);
    }
    let _ = name;
    default
}

fn observation(kind: &str, value: &str, file_id: Option<String>) -> Metadata {
    Metadata {
        source: SOURCE.into(),
        kind: kind.into(),
        value: value.into(),
        file_id,
    }
}

#[derive(Default)]
struct State {
    /// Workspace-relative paths written since the last batch.
    pending: BTreeSet<Vec<u8>>,
    /// More paths arrived than [`MAX_PENDING`].
    overflow: bool,
    /// The native watcher dropped events.
    lost: bool,
    /// The native watcher failed: nothing more is observed this session.
    failed: bool,
    stopped: bool,
    /// Bumped when ignore rules may have changed; older answers are not cached.
    epoch: u64,
    /// Exact path → ignored.
    cache: HashMap<Vec<u8>, bool>,
    /// Ignored directories holding no tracked file.
    ignored_dirs: BTreeSet<Vec<u8>>,
    /// Roots of nested repositories.
    nested_dirs: BTreeSet<Vec<u8>>,
}

impl State {
    fn forget_rules(&mut self) {
        self.cache.clear();
        self.ignored_dirs.clear();
        self.nested_dirs.clear();
        self.epoch += 1;
    }
}

struct Shared {
    state: Mutex<State>,
    wake: Condvar,
    /// An observation was dropped because the supervisor's queue was full.
    pressure: AtomicBool,
}

impl Shared {
    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|p| p.into_inner())
    }
}

/// The paths a native event reports, relative to the workspace.
struct Root {
    canonical: PathBuf,
    given: PathBuf,
}

impl Root {
    fn relative<'a>(&self, path: &'a Path) -> Option<&'a [u8]> {
        path.strip_prefix(&self.canonical)
            .or_else(|_| path.strip_prefix(&self.given))
            .ok()
            .map(|p| p.as_os_str().as_bytes())
    }
}

fn observe(shared: &Shared, root: &Root, result: notify::Result<Event>) {
    let mut state = shared.lock();
    if state.failed || state.stopped {
        return;
    }
    let event = match result {
        Ok(event) => event,
        Err(_) => {
            state.failed = true;
            state.pending.clear();
            shared.wake.notify_one();
            return;
        }
    };
    if event.need_rescan() {
        state.lost = true;
        shared.wake.notify_one();
    }
    // Any change to a `.gitignore`, a deletion included, may change what is ignored.
    if event
        .paths
        .iter()
        .filter_map(|path| root.relative(path))
        .any(|raw| file_name(raw) == b".gitignore")
    {
        state.forget_rules();
    }
    // Only content and creation count: reads, metadata, removals and the rest
    // never are edits.
    if !matches!(
        event.kind,
        EventKind::Any
            | EventKind::Create(_)
            | EventKind::Modify(ModifyKind::Data(_) | ModifyKind::Name(_) | ModifyKind::Any)
    ) {
        return;
    }
    let mut queued = false;
    for path in &event.paths {
        let Some(raw) = root.relative(path) else {
            continue;
        };
        if raw.is_empty() || raw == b".git" || raw.starts_with(b".git/") {
            continue;
        }
        if under_ignored(&state.ignored_dirs, raw)
            || below_any(&state.nested_dirs, raw)
            || state.nested_dirs.contains(raw)
        {
            continue;
        }
        if state.cache.get(raw) == Some(&true) || state.pending.contains(raw) {
            continue;
        }
        if state.pending.len() >= MAX_PENDING {
            state.overflow = true;
        } else {
            state.pending.insert(raw.to_vec());
        }
        queued = true;
    }
    if queued {
        shared.wake.notify_one();
    }
}

/// The rolling rate cap and its gap episodes: one `tracking_limit` per episode,
/// which ends after a full second without a drop.
struct Rate {
    limit: usize,
    sent: VecDeque<Instant>,
    last_drop: Option<Instant>,
}

impl Rate {
    fn new(limit: usize) -> Self {
        Rate {
            limit,
            sent: VecDeque::new(),
            last_drop: None,
        }
    }
    /// Whether one more edit may be reported now.
    fn admit(&mut self, now: Instant) -> bool {
        while self
            .sent
            .front()
            .is_some_and(|t| now.duration_since(*t) >= RATE_WINDOW)
        {
            self.sent.pop_front();
        }
        if self.sent.len() >= self.limit {
            return false;
        }
        self.sent.push_back(now);
        true
    }
    /// Records a dropped edit; true when this starts a new episode.
    fn dropped(&mut self, now: Instant) -> bool {
        episode(&mut self.last_drop, now)
    }
}

/// Records a drop at `now`; true when it starts a new episode (none in the last
/// [`RATE_WINDOW`]).
fn episode(last: &mut Option<Instant>, now: Instant) -> bool {
    let new = last.is_none_or(|t| now.duration_since(t) >= RATE_WINDOW);
    *last = Some(now);
    new
}

struct Worker {
    shared: Arc<Shared>,
    places: Places,
    workspace: PathBuf,
    tx: SyncSender<Metadata>,
    debounce: Duration,
    rate: Rate,
    /// Whether `available` stands; `lost` events flip it until the next batch.
    available: bool,
    /// When a batch was last dropped unclassified.
    unclassified: Option<Instant>,
}

impl Worker {
    /// False once the supervisor is gone.
    fn send(&self, event: Metadata) -> bool {
        match self.tx.try_send(event) {
            Ok(()) => true,
            Err(TrySendError::Full(_)) => {
                self.shared.pressure.store(true, Ordering::Relaxed);
                true
            }
            Err(TrySendError::Disconnected(_)) => false,
        }
    }

    fn run(mut self) {
        loop {
            {
                let mut state = self.shared.lock();
                while state.pending.is_empty()
                    && !state.overflow
                    && !state.lost
                    && !state.failed
                    && !state.stopped
                {
                    state = self
                        .shared
                        .wake
                        .wait(state)
                        .unwrap_or_else(|p| p.into_inner());
                }
                if state.stopped {
                    return;
                }
                if state.failed {
                    drop(state);
                    // Git status still covers changes for the rest of the session.
                    self.send(observation("observer_state", "unavailable", None));
                    return;
                }
                // Collect the window's writes without holding up a stop.
                let deadline = Instant::now() + self.debounce;
                while !state.stopped && !state.failed {
                    let now = Instant::now();
                    if now >= deadline {
                        break;
                    }
                    state = self
                        .shared
                        .wake
                        .wait_timeout(state, deadline - now)
                        .map(|(s, _)| s)
                        .unwrap_or_else(|p| p.into_inner().0);
                }
                if state.stopped {
                    return;
                }
                if state.failed {
                    continue;
                }
            }
            if !self.batch() {
                return;
            }
        }
    }

    /// One window: classify its paths and report the edits. False once the
    /// supervisor is gone.
    fn batch(&mut self) -> bool {
        let (batch, overflow, lost, epoch, known, cached) = {
            let mut state = self.shared.lock();
            let batch = std::mem::take(&mut state.pending);
            let cached: BTreeSet<Vec<u8>> = batch
                .iter()
                .filter(|p| state.cache.get(*p) == Some(&false))
                .cloned()
                .collect();
            (
                batch,
                std::mem::take(&mut state.overflow),
                std::mem::take(&mut state.lost),
                state.epoch,
                state.nested_dirs.clone(),
                cached,
            )
        };
        if lost && self.available {
            self.available = false;
            if !self.send(observation("observer_state", "unavailable", None)) {
                return false;
            }
        }
        // Paths inside nested repositories are never asked about (check-ignore
        // refuses them) and never count.
        let mut nested = known;
        let mut plain = BTreeSet::new();
        let batch: BTreeSet<Vec<u8>> = batch
            .into_iter()
            .filter(|p| {
                !nested_root(&self.places.root, p, &mut nested, &mut plain) && !nested.contains(p)
            })
            .collect();
        let unknown: BTreeSet<Vec<u8>> = batch.difference(&cached).cloned().collect();
        let (asked, rest) = query(&unknown);
        let result = if asked.is_empty() {
            Ok((BTreeSet::new(), vec![]))
        } else {
            classify_within(&self.places, &asked, CLASSIFY_DEADLINE)
        };
        let kept: Vec<Vec<u8>> = {
            let mut state = self.shared.lock();
            for root in nested {
                if state.nested_dirs.len() < MAX_IGNORED_DIRS {
                    state.nested_dirs.insert(root);
                }
            }
            match &result {
                Ok((ignored, learned)) => {
                    let unclassified: BTreeSet<&Vec<u8>> = rest.iter().collect();
                    let kept: Vec<Vec<u8>> = batch
                        .iter()
                        .filter(|p| {
                            cached.contains(*p)
                                || (!unclassified.contains(p)
                                    && !ignored.contains(*p)
                                    && !learned.iter().any(|d| under(d, p)))
                        })
                        .cloned()
                        .collect();
                    // Answers from before an ignore-rule change are used once, never kept.
                    if state.epoch == epoch {
                        if state.cache.len() + unknown.len() > MAX_CACHE {
                            state.cache.clear();
                        }
                        for path in unknown.iter().filter(|p| !unclassified.contains(p)) {
                            let is_ignored =
                                ignored.contains(path) || learned.iter().any(|d| under(d, path));
                            state.cache.insert(path.clone(), is_ignored);
                        }
                        for directory in learned {
                            if state.ignored_dirs.len() < MAX_IGNORED_DIRS {
                                state.ignored_dirs.insert(directory.clone());
                            }
                        }
                    }
                    kept
                }
                Err(_) => Vec::new(),
            }
        };
        // Nothing unverified is reported: the batch (or its unasked part) is a
        // gap, reported once per episode.
        if (result.is_err() || !rest.is_empty())
            && episode(&mut self.unclassified, Instant::now())
            && !self.send(observation("observer_gap", "queue_pressure", None))
        {
            return false;
        }
        if !self.available {
            self.available = true;
            if !self.send(observation("observer_state", "available", None)) {
                return false;
            }
        }
        let now = Instant::now();
        let mut episode = false;
        if overflow {
            episode |= self.rate.dropped(now);
        }
        let mut edits = vec![];
        for path in kept {
            // Only existing regular files inside the workspace, never through a
            // symlink, have an identity; deletions and directories drop out here.
            let Some(file_id) = crate::provider::file_identity(
                &self.workspace,
                &self.workspace.join(OsStr::from_bytes(&path)),
            ) else {
                continue;
            };
            if !self.rate.admit(now) {
                episode |= self.rate.dropped(now);
                break;
            }
            edits.push(observation("edit", "write", Some(file_id)));
        }
        if episode && !self.send(observation("observer_gap", "tracking_limit", None)) {
            return false;
        }
        edits.into_iter().all(|edit| self.send(edit))
    }
}

pub struct Watcher {
    watcher: Option<RecommendedWatcher>,
    shared: Arc<Shared>,
    rx: Option<Receiver<Metadata>>,
    startup: VecDeque<Metadata>,
    next_poll: Instant,
}

impl Watcher {
    /// Observes `workspace` (a real directory, not a symlink) of the repository
    /// whose Git directory is `common`. A watcher that cannot start reports
    /// `observer_state=unavailable` once; otherwise `available` comes first.
    pub fn start(workspace: &Path, common: &Path) -> Watcher {
        let Some(canonical) = std::fs::symlink_metadata(workspace)
            .ok()
            .filter(|m| m.is_dir())
            .and_then(|_| workspace.canonicalize().ok())
        else {
            return Self::unavailable();
        };
        let rate = tuning("ATLAS_WORKSPACE_WATCH_RATE_LIMIT", RATE_LIMIT as u64) as usize;
        let Some((mut watch, shared)) = Self::detached(&canonical, common, rate) else {
            return Self::unavailable();
        };
        let root = Root {
            canonical: canonical.clone(),
            given: workspace.to_path_buf(),
        };
        let watcher = notify::recommended_watcher(move |result| observe(&shared, &root, result))
            .ok()
            .and_then(|mut watcher| {
                if watcher.watch(&canonical, RecursiveMode::Recursive).is_err() {
                    retire_watcher(watcher);
                    return None;
                }
                Some(watcher)
            });
        if watcher.is_none() {
            return Self::unavailable();
        }
        watch.watcher = watcher;
        watch
    }

    /// Reports `observer_state=unavailable` once and nothing else.
    pub fn unavailable() -> Watcher {
        Watcher {
            watcher: None,
            shared: Arc::new(Shared {
                state: Mutex::new(State {
                    stopped: true,
                    ..State::default()
                }),
                wake: Condvar::new(),
                pressure: AtomicBool::new(false),
            }),
            rx: None,
            startup: VecDeque::from([observation("observer_state", "unavailable", None)]),
            next_poll: Instant::now(),
        }
    }

    /// The worker without a native watcher (tests feed [`observe`] directly);
    /// `available` is reported first.
    fn detached(workspace: &Path, common: &Path, rate: usize) -> Option<(Watcher, Arc<Shared>)> {
        let shared = Arc::new(Shared {
            state: Mutex::new(State::default()),
            wake: Condvar::new(),
            pressure: AtomicBool::new(false),
        });
        let (tx, rx) = mpsc::sync_channel(QUEUE);
        let worker = Worker {
            shared: Arc::clone(&shared),
            places: Places::new(workspace, common),
            workspace: workspace.to_path_buf(),
            tx,
            debounce: Duration::from_millis(tuning(
                "ATLAS_WORKSPACE_WATCH_DEBOUNCE_MS",
                DEBOUNCE.as_millis() as u64,
            )),
            rate: Rate::new(rate),
            available: true,
            unclassified: None,
        };
        std::thread::Builder::new()
            .name("atlas-workspace-watch".into())
            .spawn(move || worker.run())
            .ok()?;
        Some((
            Watcher {
                watcher: None,
                shared: Arc::clone(&shared),
                rx: Some(rx),
                startup: VecDeque::from([observation("observer_state", "available", None)]),
                next_poll: Instant::now(),
            },
            shared,
        ))
    }

    /// At most [`POLL_EVENTS`] observations, at most every [`POLL_INTERVAL`].
    pub fn poll(&mut self) -> Vec<Metadata> {
        let mut out: Vec<Metadata> = self.startup.drain(..).collect();
        if Instant::now() < self.next_poll {
            return out;
        }
        self.next_poll = Instant::now() + POLL_INTERVAL;
        if self.shared.pressure.swap(false, Ordering::Relaxed) {
            out.push(observation("observer_gap", "queue_pressure", None));
        }
        if let Some(rx) = &self.rx {
            out.extend(std::iter::from_fn(|| rx.try_recv().ok()).take(POLL_EVENTS));
        }
        out
    }
}

impl Drop for Watcher {
    fn drop(&mut self) {
        self.shared.lock().stopped = true;
        self.shared.wake.notify_all();
        // Never join the worker (it may be waiting on `git check-ignore`), and
        // never block a stop on the native watcher's teardown.
        if let Some(watcher) = self.watcher.take() {
            retire_watcher(watcher);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use notify::event::{AccessKind, CreateKind, DataChange, MetadataKind, RemoveKind};
    use std::process::Command;

    struct Fixture {
        _dir: tempfile::TempDir,
        root: PathBuf,
        watch: Watcher,
        shared: Arc<Shared>,
    }

    fn git(root: &Path, args: &[&str]) {
        assert!(Command::new("/usr/bin/git")
            .arg("-C")
            .arg(root)
            .args(args)
            .output()
            .unwrap()
            .status
            .success());
    }

    fn fixture(rate: Option<usize>) -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        git(&root, &["init", "-q"]);
        std::fs::write(root.join(".gitignore"), "build/\n*.log\n").unwrap();
        let (watch, shared) =
            Watcher::detached(&root, &root.join(".git"), rate.unwrap_or(RATE_LIMIT)).unwrap();
        Fixture {
            _dir: dir,
            root,
            watch,
            shared,
        }
    }

    impl Fixture {
        fn write(&self, relative: &str, kind: EventKind) {
            let path = self.root.join(relative);
            if let Some(parent) = path.parent() {
                std::fs::create_dir_all(parent).unwrap();
            }
            std::fs::write(&path, b"x").unwrap();
            self.event(relative, kind);
        }
        fn event(&self, relative: &str, kind: EventKind) {
            let root = Root {
                canonical: self.root.clone(),
                given: self.root.clone(),
            };
            observe(
                &self.shared,
                &root,
                Ok(Event::new(kind).add_path(self.root.join(relative))),
            );
        }
        /// Everything reported within `wait`.
        fn collect(&mut self, wait: Duration) -> Vec<Metadata> {
            let deadline = Instant::now() + wait;
            let mut out = vec![];
            while Instant::now() < deadline {
                self.watch.next_poll = Instant::now();
                out.extend(self.watch.poll());
                std::thread::sleep(Duration::from_millis(20));
            }
            out
        }
    }

    fn data() -> EventKind {
        EventKind::Modify(ModifyKind::Data(DataChange::Content))
    }

    fn edits(events: &[Metadata]) -> Vec<String> {
        use base64::Engine;
        events
            .iter()
            .filter(|e| e.kind == "edit")
            .map(|e| {
                String::from_utf8(
                    base64::engine::general_purpose::STANDARD
                        .decode(e.file_id.as_ref().unwrap())
                        .unwrap(),
                )
                .unwrap()
            })
            .collect()
    }

    fn values<'a>(events: &'a [Metadata], kind: &str) -> Vec<&'a str> {
        events
            .iter()
            .filter(|e| e.kind == kind)
            .map(|e| e.value.as_str())
            .collect()
    }

    #[test]
    fn writes_in_one_window_coalesce_and_later_saves_repeat() {
        let mut f = fixture(None);
        for _ in 0..5 {
            f.write("README.md", data());
        }
        f.write("src/main.rs", EventKind::Create(CreateKind::File));
        let first = f.collect(Duration::from_millis(700));
        assert_eq!(values(&first, "observer_state"), ["available"]);
        assert_eq!(edits(&first), ["README.md", "src/main.rs"]);
        f.write("README.md", data());
        assert_eq!(edits(&f.collect(Duration::from_millis(600))), ["README.md"]);
    }

    #[test]
    fn reads_metadata_and_removals_are_never_edits() {
        let mut f = fixture(None);
        f.write("a.txt", EventKind::Access(AccessKind::Read));
        f.write(
            "b.txt",
            EventKind::Modify(ModifyKind::Metadata(MetadataKind::Any)),
        );
        f.event("c.txt", EventKind::Remove(RemoveKind::File));
        f.write("d.txt", EventKind::Other);
        // A write to a file that is gone by the batch has no identity.
        f.write("gone.txt", data());
        std::fs::remove_file(f.root.join("gone.txt")).unwrap();
        f.write("control.txt", data());
        assert_eq!(
            edits(&f.collect(Duration::from_millis(700))),
            ["control.txt"]
        );
    }

    #[test]
    fn ignored_nested_git_symlinks_and_directories_never_edit() {
        let mut f = fixture(None);
        f.write("build/out.o", data());
        f.write("app.log", data());
        f.write(".git/index.lock", data());
        f.event(".git", data());
        let nested = f.root.join("vendor/lib");
        std::fs::create_dir_all(&nested).unwrap();
        git(&nested, &["init", "-q"]);
        f.write("vendor/lib/x.c", data());
        std::fs::create_dir_all(f.root.join("dir")).unwrap();
        f.event("dir", EventKind::Create(CreateKind::Folder));
        std::os::unix::fs::symlink(f.root.join("control.txt"), f.root.join("link")).unwrap();
        f.event("link", data());
        f.write("control.txt", data());
        // Saving `.gitignore` (same rules) is itself an edit.
        std::fs::write(f.root.join(".gitignore"), "build/\n*.log\n").unwrap();
        f.event(".gitignore", data());
        let mut got = edits(&f.collect(Duration::from_millis(900)));
        got.sort();
        assert_eq!(got, [".gitignore", "control.txt"]);
        // Learned ignored directories are skipped before classification.
        assert!(
            f.shared.lock().cache.get(b"build/out.o".as_slice()) == Some(&true)
                || f.shared.lock().ignored_dirs.contains(b"build".as_slice())
        );
    }

    #[test]
    fn a_burst_past_the_cap_is_one_gap_and_later_writes_still_arrive() {
        let mut f = fixture(Some(4));
        for i in 0..20 {
            f.write(&format!("f{i:02}.txt"), data());
        }
        let burst = f.collect(Duration::from_millis(700));
        assert_eq!(edits(&burst).len(), 4);
        assert_eq!(values(&burst, "observer_gap"), ["tracking_limit"]);
        // After a full second under the cap, a single write arrives.
        std::thread::sleep(Duration::from_millis(1100));
        f.write("late.txt", data());
        let later = f.collect(Duration::from_millis(600));
        assert_eq!(edits(&later), ["late.txt"]);
        assert!(values(&later, "observer_gap").is_empty());
    }

    #[test]
    fn pending_overflow_is_a_tracking_limit() {
        let mut f = fixture(None);
        {
            let mut state = f.shared.lock();
            for i in 0..MAX_PENDING {
                state.pending.insert(format!("p{i}").into_bytes());
            }
        }
        f.write("over.txt", data());
        assert!(f.shared.lock().overflow);
        let events = f.collect(Duration::from_millis(900));
        assert_eq!(values(&events, "observer_gap"), ["tracking_limit"]);
    }

    #[test]
    fn dropped_events_flip_availability_and_a_failure_ends_observation() {
        let mut f = fixture(None);
        assert_eq!(
            values(&f.collect(Duration::from_millis(100)), "observer_state"),
            ["available"]
        );
        f.shared.lock().lost = true;
        f.shared.wake.notify_one();
        f.write("after.txt", data());
        let events = f.collect(Duration::from_millis(700));
        assert_eq!(
            values(&events, "observer_state"),
            ["unavailable", "available"]
        );
        assert_eq!(edits(&events), ["after.txt"]);
        let root = Root {
            canonical: f.root.clone(),
            given: f.root.clone(),
        };
        observe(
            &f.shared,
            &root,
            Err(notify::Error::generic("fixture failure")),
        );
        f.write("never.txt", data());
        let events = f.collect(Duration::from_millis(700));
        assert_eq!(values(&events, "observer_state"), ["unavailable"]);
        assert!(edits(&events).is_empty());
    }

    #[test]
    fn a_failed_classification_reports_nothing_unverified() {
        let mut f = fixture(None);
        // Git can no longer read the repository: classification fails.
        std::fs::rename(f.root.join(".git"), f.root.join("moved-git")).unwrap();
        f.write("x.txt", data());
        let events = f.collect(Duration::from_millis(900));
        assert!(edits(&events).is_empty());
        assert_eq!(values(&events, "observer_gap"), ["queue_pressure"]);
    }

    #[test]
    fn deleting_the_gitignore_forgets_what_it_ignored() {
        let mut f = fixture(None);
        f.write("app.log", data());
        f.write("control.txt", data());
        assert_eq!(
            edits(&f.collect(Duration::from_millis(700))),
            ["control.txt"]
        );
        std::fs::remove_file(f.root.join(".gitignore")).unwrap();
        f.event(".gitignore", EventKind::Remove(RemoveKind::File));
        f.write("app.log", data());
        assert_eq!(edits(&f.collect(Duration::from_millis(700))), ["app.log"]);
    }

    #[test]
    fn repeated_classification_failures_are_one_gap() {
        let mut f = fixture(None);
        std::fs::rename(f.root.join(".git"), f.root.join("moved-git")).unwrap();
        for i in 0..3 {
            f.write(&format!("x{i}.txt"), data());
            std::thread::sleep(Duration::from_millis(300));
        }
        let events = f.collect(Duration::from_millis(700));
        assert!(edits(&events).is_empty());
        assert_eq!(values(&events, "observer_gap"), ["queue_pressure"]);
    }

    #[test]
    fn stop_never_waits_for_the_worker() {
        let f = fixture(None);
        f.write("x.txt", data());
        let started = Instant::now();
        drop(f.watch);
        assert!(started.elapsed() < Duration::from_millis(50));
    }

    #[test]
    fn an_unusable_workspace_is_unavailable_once() {
        let dir = tempfile::tempdir().unwrap();
        let target = dir.path().join("real");
        std::fs::create_dir(&target).unwrap();
        let link = dir.path().join("link");
        std::os::unix::fs::symlink(&target, &link).unwrap();
        for workspace in [link, dir.path().join("missing")] {
            let mut watch = Watcher::start(&workspace, dir.path());
            let events: Vec<Metadata> = watch.poll();
            assert_eq!(values(&events, "observer_state"), ["unavailable"]);
            watch.next_poll = Instant::now();
            assert!(watch.poll().is_empty());
        }
    }
}
