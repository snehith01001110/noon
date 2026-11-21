//! AM4: writes to a running agent's workspace, whatever program makes them.
//!
//! A native watcher (FSEvents) on the ISO workspace collects changed paths. A
//! worker thread takes every path pending at the end of a 250 ms window as one
//! batch, drops those the repository's own ignore rules ignore (the
//! classification the map's watcher uses: `git check-ignore` with
//! repository-local rules), keeps existing regular files inside the workspace
//! (`provider::file_identity`), and emits one `workspace_watch/edit/write` per
//! file per window, at most [`RATE_LIMIT`] a second. Whoever writes counts: the
//! agent, a formatter, a script. A partial observation, not an audit: it never
//! reads file contents, never writes to the workspace and never runs anything
//! but Git's read-only ignore check.
use crate::architecture::watch::{
    below_any, classify, file_name, nested_root, query, under, under_ignored, Classified, Places,
};
use crate::git_activity::Metadata;
use notify::event::ModifyKind;
use notify::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher as _};
use std::collections::{BTreeSet, HashMap, VecDeque};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

pub const SOURCE: &str = "workspace_watch";
/// Paths pending at the end of this window form one batch: a file saved every
/// 50 ms yields one edit per window.
const DEBOUNCE: Duration = Duration::from_millis(250);
/// Edits per rolling second per session; beyond it a batch's rest is dropped.
const RATE_LIMIT: usize = 16;
/// Bounds: unclassified paths waiting, cached answers, learned directories, the
/// queue to the supervisor, and one poll's events.
const MAX_PENDING: usize = 1024;
const MAX_CACHE: usize = 16_384;
const MAX_LEARNED: usize = 4096;
const QUEUE: usize = 256;
const POLL_EVENTS: usize = 16;
const POLL_INTERVAL: Duration = Duration::from_millis(50);
const CLASSIFY_DEADLINE: Duration = Duration::from_secs(2);
/// A refused query of at most this many paths is asked again path by path (each
/// alone costs about 30 ms of Git, well inside [`CLASSIFY_DEADLINE`]).
const MAX_SPLIT: usize = 16;
/// Saves announced at once (ED0's OwnWrite); the oldest gives way.
const MAX_OWN_WRITES: usize = 64;

/// An edit's values: a file written (or created, or renamed to), and (SK2c) a
/// path gone (deleted, or renamed away). A removal reaches the code graph's
/// delta tracker only, never the activity journal: the map's touches and a
/// task's Working stay writes.
pub const WRITE: &str = "write";
pub const REMOVE: &str = "remove";

/// SK2c review: paths remembered as written, for their removals.
const MAX_WRITTEN: usize = 4096;

/// SK2c: the identity of a path that no longer exists under `root`: its raw
/// relative bytes, when nothing at it (not even a link) remains, it names no
/// `.git` part, and no folder above it that still exists is a link.
fn removed_identity(root: &Path, raw: &[u8]) -> Option<String> {
    if raw.is_empty()
        || raw.len() > 2048
        || raw
            .split(|b| *b == b'/')
            .any(|s| s.is_empty() || s == b"." || s == b".." || s.eq_ignore_ascii_case(b".git"))
    {
        return None;
    }
    let path = root.join(std::ffi::OsStr::from_bytes(raw));
    match std::fs::symlink_metadata(&path) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        _ => return None,
    }
    let mut ancestor = path.parent();
    while let Some(folder) = ancestor.filter(|f| f.starts_with(root) && *f != root) {
        if let Ok(metadata) = std::fs::symlink_metadata(folder) {
            if metadata.file_type().is_symlink() {
                return None;
            }
        }
        ancestor = folder.parent();
    }
    Some(base64::Engine::encode(
        &base64::engine::general_purpose::STANDARD,
        raw,
    ))
}

/// The vocabulary: `edit` (`write` or `remove`, with a file), `observer_state`
/// and `observer_gap`.
pub fn valid(kind: &str, value: &str) -> bool {
    match kind {
        "edit" => value == WRITE || value == REMOVE,
        "observer_state" => ["available", "unavailable"].contains(&value),
        "observer_gap" => ["tracking_limit", "queue_pressure"].contains(&value),
        _ => false,
    }
}

fn metadata(kind: &str, value: &str, file_id: Option<String>) -> Metadata {
    Metadata {
        source: SOURCE.into(),
        kind: kind.into(),
        value: value.into(),
        file_id,
    }
}

/// Debug-only overrides for the live tests (pattern of the map's watcher).
fn tuned(name: &str, default: u64) -> u64 {
    #[cfg(debug_assertions)]
    if let Some(value) = std::env::var(name).ok().and_then(|v| v.parse::<u64>().ok()) {
        return value.max(1);
    }
    let _ = name;
    default
}

#[derive(Default)]
struct State {
    pending: BTreeSet<Vec<u8>>,
    /// More paths arrived than [`MAX_PENDING`]: a tracking limit.
    overflow: bool,
    /// The native watcher dropped events (a rescan): availability flips.
    lost: bool,
    /// The native watcher failed: unavailable for the rest of the session.
    failed: bool,
    stopped: bool,
    /// Exact path → ignored, and learned directories, as the map's watcher keeps
    /// them; bumped and cleared when ignore rules may have changed.
    cache: HashMap<Vec<u8>, bool>,
    ignored_dirs: BTreeSet<Vec<u8>>,
    nested_dirs: BTreeSet<Vec<u8>>,
    epoch: u64,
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
    /// OG3: while Git rewrites the workspace, what it writes isn't queued.
    writing: std::sync::OnceLock<Arc<crate::git_writing::GitWriting>>,
}

impl Shared {
    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|p| p.into_inner())
    }
}

pub struct Watcher {
    shared: Arc<Shared>,
    native: Option<RecommendedWatcher>,
    events: mpsc::Receiver<Metadata>,
    pressure: Arc<AtomicBool>,
    initial: VecDeque<Metadata>,
    next_poll: Instant,
    /// The user's own saves (ED0): file id and until when its first edit is
    /// theirs, not the agent's.
    own_writes: VecDeque<(String, Instant)>,
}

impl Watcher {
    /// ED0: the user saves `file_id` now. Its first edit seen before `until`
    /// is dropped, so the save is never counted as the agent's write. An edit
    /// reaches `poll` at least one window (250 ms) after the write, so an
    /// announcement sent just before the write is always here first.
    pub fn expect_own_write(&mut self, file_id: String, until: Instant) {
        let now = Instant::now();
        self.own_writes.retain(|(_, at)| *at > now);
        if self.own_writes.len() >= MAX_OWN_WRITES {
            self.own_writes.pop_front();
        }
        self.own_writes.push_back((file_id, until));
    }

    /// Whether `event` is an announced save's edit (and forgets the
    /// announcement once it is).
    fn own_write(&mut self, event: &Metadata) -> bool {
        if self.own_writes.is_empty() || event.kind != "edit" {
            return false;
        }
        let now = Instant::now();
        self.own_writes.retain(|(_, at)| *at > now);
        let Some(file) = &event.file_id else {
            return false;
        };
        match self.own_writes.iter().position(|(id, _)| id == file) {
            Some(index) => {
                self.own_writes.remove(index);
                true
            }
            None => false,
        }
    }
    /// Watches `workspace` (a canonical, non-symlink directory: the session's ISO
    /// worktree) whose common Git directory is `common`. An error means no
    /// observation; the caller reports it unavailable.
    pub fn new(workspace: &Path, common: &Path) -> anyhow::Result<Watcher> {
        let meta = std::fs::symlink_metadata(workspace)?;
        anyhow::ensure!(
            meta.is_dir() && !meta.file_type().is_symlink(),
            "Workspace is not a directory"
        );
        let root = workspace.canonicalize()?;
        anyhow::ensure!(root == workspace, "Noncanonical workspace");
        let mut watcher = Self::detached(&root, common);
        let shared = Arc::clone(&watcher.shared);
        let watched = root.clone();
        let mut native = notify::recommended_watcher(move |result| {
            observe(&shared, &watched, result);
        })?;
        native.watch(&root, RecursiveMode::Recursive)?;
        watcher.native = Some(native);
        Ok(watcher)
    }

    /// OG3: drop what Git writes while `writing` says it rewrites the workspace.
    pub fn follow_git(&self, writing: Arc<crate::git_writing::GitWriting>) {
        let _ = self.shared.writing.set(writing);
    }

    /// The worker without a native watcher: tests feed [`observe`] directly.
    fn detached(root: &Path, common: &Path) -> Watcher {
        let shared = Arc::new(Shared {
            state: Mutex::new(State::default()),
            wake: Condvar::new(),
            writing: std::sync::OnceLock::new(),
        });
        let (sender, events) = mpsc::sync_channel(QUEUE);
        let pressure = Arc::new(AtomicBool::new(false));
        let worker = Worker {
            shared: Arc::clone(&shared),
            places: Places::new(root, common),
            root: root.to_path_buf(),
            sender,
            pressure: Arc::clone(&pressure),
            window: Duration::from_millis(tuned(
                "ATLAS_WORKSPACE_WATCH_DEBOUNCE_MS",
                DEBOUNCE.as_millis() as u64,
            )),
            limit: tuned("ATLAS_WORKSPACE_WATCH_RATE_LIMIT", RATE_LIMIT as u64) as usize,
            emitted: VecDeque::new(),
            limited_at: None,
            classify_failed: false,
            written: Default::default(),
            written_order: VecDeque::new(),
        };
        // Never joined: the worker may be inside `git check-ignore` when the
        // session stops, and stopping must not wait for it.
        let _ = std::thread::Builder::new()
            .name("atlas-workspace-watch".into())
            .spawn(move || worker.run());
        Watcher {
            shared,
            native: None,
            events,
            pressure,
            initial: [metadata("observer_state", "available", None)].into(),
            next_poll: Instant::now(),
            own_writes: VecDeque::new(),
        }
    }

    /// At most [`POLL_EVENTS`] observations, at most every [`POLL_INTERVAL`].
    pub fn poll(&mut self) -> Vec<Metadata> {
        let now = Instant::now();
        if now < self.next_poll {
            return vec![];
        }
        self.next_poll = now + POLL_INTERVAL;
        let mut out = Vec::new();
        if self.pressure.swap(false, Ordering::Relaxed) {
            out.push(metadata("observer_gap", "queue_pressure", None));
        }
        while out.len() < POLL_EVENTS {
            if let Some(event) = self.initial.pop_front() {
                out.push(event);
            } else if let Ok(event) = self.events.try_recv() {
                if !self.own_write(&event) {
                    out.push(event);
                }
            } else {
                break;
            }
        }
        out
    }
}

impl Drop for Watcher {
    fn drop(&mut self) {
        self.shared.lock().stopped = true;
        self.shared.wake.notify_all();
        // FSEvents teardown can take a moment: off the supervisor's loop.
        if let Some(native) = self.native.take() {
            let _ = std::thread::Builder::new()
                .name("atlas-workspace-unwatch".into())
                .spawn(move || drop(native));
        }
    }
}

/// The native watcher's callback: queues changed paths under `root`.
fn observe(shared: &Shared, root: &Path, result: notify::Result<Event>) {
    // OG3: Git's own writes (a merge, a checkout, a stash in this workspace) aren't
    // the agent's edits; the relist a finished Git command asks for follows them.
    let git = shared
        .writing
        .get()
        .is_some_and(|w| w.writing(Instant::now()));
    let mut state = shared.lock();
    let event = match result {
        Ok(event) => event,
        Err(_) => {
            state.failed = true;
            shared.wake.notify_one();
            return;
        }
    };
    if event.need_rescan() {
        state.lost = true;
    }
    // Writes, creations, renames and (SK2c) deletions; never reads or
    // metadata. A path gone when its batch is read is a removal.
    let wanted = matches!(
        event.kind,
        EventKind::Create(_)
            | EventKind::Remove(_)
            | EventKind::Modify(ModifyKind::Data(_) | ModifyKind::Name(_) | ModifyKind::Any)
            | EventKind::Any
    );
    if wanted {
        for path in &event.paths {
            let Ok(relative) = path.strip_prefix(root) else {
                continue;
            };
            let raw = relative.as_os_str().as_bytes();
            if raw.is_empty() || raw == b".git" || raw.starts_with(b".git/") {
                continue;
            }
            // A save's temporary file (ED0): never an edit of its own. Nor is OS or
            // editor clutter (P0.7: Finder's `.DS_Store`, a swap file), which no
            // map shows.
            if file_name(raw).starts_with(crate::file_write::TEMP_PREFIX)
                || crate::architecture::inventory::is_clutter(raw)
            {
                continue;
            }
            if under_ignored(&state.ignored_dirs, raw) || below_any(&state.nested_dirs, raw) {
                continue;
            }
            if file_name(raw) == b".gitignore" {
                state.forget_rules();
            }
            if git {
                continue;
            }
            if state.pending.len() >= MAX_PENDING && !state.pending.contains(raw) {
                state.overflow = true;
            } else {
                state.pending.insert(raw.to_vec());
            }
        }
    }
    shared.wake.notify_one();
}

struct Worker {
    shared: Arc<Shared>,
    places: Places,
    root: PathBuf,
    sender: mpsc::SyncSender<Metadata>,
    pressure: Arc<AtomicBool>,
    window: Duration,
    limit: usize,
    /// When recent edits were emitted (the rolling second).
    emitted: VecDeque<Instant>,
    /// When the current tracking-limit episode last dropped an edit.
    limited_at: Option<Instant>,
    classify_failed: bool,
    /// SK2c review: paths this watcher reported written, newest last (at most
    /// `MAX_WRITTEN`). Only one of them is reported removed: an atomic save's
    /// temporary file, gone before its batch is read, never is, and a file
    /// older than the watcher is Git status's to report.
    written: std::collections::HashSet<Vec<u8>>,
    written_order: VecDeque<Vec<u8>>,
}

impl Worker {
    fn send(&self, event: Metadata) {
        if self.sender.try_send(event).is_err() {
            self.pressure.store(true, Ordering::Relaxed);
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
                    self.send(metadata("observer_state", "unavailable", None));
                    return;
                }
            }
            std::thread::sleep(self.window);
            let (batch, overflow, lost, epoch, mut nested) = {
                let mut state = self.shared.lock();
                if state.stopped {
                    return;
                }
                (
                    std::mem::take(&mut state.pending),
                    std::mem::take(&mut state.overflow),
                    std::mem::take(&mut state.lost),
                    state.epoch,
                    state.nested_dirs.clone(),
                )
            };
            if lost {
                self.send(metadata("observer_state", "unavailable", None));
            }
            let edits = self.edits(batch, epoch, &mut nested);
            self.emit(edits, overflow);
            if lost {
                self.send(metadata("observer_state", "available", None));
            }
        }
    }

    /// The batch's files that count: not in a nested repository, not ignored by
    /// repository-local rules, existing regular files with an identity
    /// (`write`), or paths gone (`remove`, SK2c).
    fn edits(
        &mut self,
        batch: BTreeSet<Vec<u8>>,
        epoch: u64,
        nested: &mut BTreeSet<Vec<u8>>,
    ) -> Vec<(String, &'static str)> {
        let mut plain = BTreeSet::new();
        let batch: BTreeSet<Vec<u8>> = batch
            .into_iter()
            .filter(|p| !nested_root(&self.root, p, nested, &mut plain))
            .collect();
        let (known, unknown): (Vec<_>, Vec<_>) = {
            let state = self.shared.lock();
            batch
                .iter()
                .cloned()
                .partition(|p| state.cache.contains_key(p))
        };
        let mut ignored: BTreeSet<Vec<u8>> = {
            let state = self.shared.lock();
            known
                .into_iter()
                .filter(|p| state.cache.get(p) == Some(&true))
                .collect()
        };
        if !unknown.is_empty() {
            let unknown: BTreeSet<Vec<u8>> = unknown.into_iter().collect();
            let (asked, rest) = query(&unknown);
            let answer = if asked.is_empty() {
                Ok((BTreeSet::new(), vec![]))
            } else {
                classify_batch(&self.places, &asked)
            };
            match answer {
                // Never emit unverified edits: a failed classification drops the batch.
                Err(_) => {
                    if !self.classify_failed {
                        self.send(metadata("observer_gap", "queue_pressure", None));
                    }
                    self.classify_failed = true;
                    return vec![];
                }
                Ok((answer, learned)) => {
                    self.classify_failed = false;
                    let mut state = self.shared.lock();
                    for path in &unknown {
                        let is_ignored = answer.contains(path)
                            || learned.iter().any(|d| under(d, path))
                            // Over the query budget: unverified, so not an edit.
                            || rest.contains(path);
                        if is_ignored {
                            ignored.insert(path.clone());
                        }
                        // Answers computed before a rules change are used once, not kept.
                        if state.epoch == epoch && !rest.contains(path) {
                            if state.cache.len() >= MAX_CACHE {
                                state.cache.clear();
                            }
                            state.cache.insert(path.clone(), is_ignored);
                        }
                    }
                    if state.epoch == epoch {
                        for directory in learned {
                            if state.ignored_dirs.len() < MAX_LEARNED {
                                state.ignored_dirs.insert(directory);
                            }
                        }
                        for root in nested.iter() {
                            if state.nested_dirs.len() < MAX_LEARNED {
                                state.nested_dirs.insert(root.clone());
                            }
                        }
                    }
                }
            }
        }
        let mut out = Vec::new();
        for p in batch.iter().filter(|p| !ignored.contains(*p)) {
            let path = self.root.join(std::ffi::OsStr::from_bytes(p));
            if let Some(file) = crate::provider::file_identity(&self.root, &path) {
                self.remember(p);
                out.push((file, WRITE));
            } else if self.written.contains(p) {
                if let Some(file) = removed_identity(&self.root, p) {
                    self.written.remove(p);
                    out.push((file, REMOVE));
                }
            }
        }
        out
    }

    /// SK2c review: a path reported written, for its removal later.
    fn remember(&mut self, raw: &[u8]) {
        if self.written.insert(raw.to_vec()) {
            self.written_order.push_back(raw.to_vec());
        }
        while self.written.len() > MAX_WRITTEN {
            match self.written_order.pop_front() {
                Some(old) => {
                    self.written.remove(&old);
                }
                None => break,
            }
        }
        // Paths already removed leave stale entries behind; keep the queue bounded.
        if self.written_order.len() > 2 * MAX_WRITTEN {
            let written = &self.written;
            self.written_order.retain(|p| written.contains(p));
        }
    }

    /// Emits edits under the rate cap, with one tracking-limit gap per episode (an
    /// episode ends after a full second under the cap).
    fn emit(&mut self, edits: Vec<(String, &'static str)>, overflow: bool) {
        // A quiet second ends the episode even without a batch under the cap, so
        // the next burst reports its own gap.
        if self
            .limited_at
            .is_some_and(|t| t.elapsed() >= Duration::from_secs(1))
        {
            self.limited_at = None;
        }
        let mut limited = overflow;
        // SK2c review: removals (bounded by the paths reported written) never
        // take a write's place under the rate cap.
        let (removals, edits): (Vec<_>, Vec<_>) =
            edits.into_iter().partition(|(_, v)| *v == REMOVE);
        for (file, value) in removals {
            self.send(metadata("edit", value, Some(file)));
        }
        for (file, value) in edits {
            let now = Instant::now();
            while self
                .emitted
                .front()
                .is_some_and(|t| now.duration_since(*t) >= Duration::from_secs(1))
            {
                self.emitted.pop_front();
            }
            if self.emitted.len() >= self.limit {
                limited = true;
                break;
            }
            self.emitted.push_back(now);
            self.send(metadata("edit", value, Some(file)));
        }
        if limited {
            if self.limited_at.is_none() {
                self.send(metadata("observer_gap", "tracking_limit", None));
            }
            self.limited_at = Some(Instant::now());
        }
    }
}

/// `classify`, or, when Git refuses the whole query, each path alone within the
/// same deadline. One path can fail a query of paths that are fine: one inside a
/// submodule folder that isn't checked out (an empty folder in every new
/// workspace: "Pathspec … is in submodule") or beyond a symbolic link. A path
/// refused alone is never one that counts, so it's answered as ignored. An error
/// when no path gets an answer (Git failing), when the deadline runs out (a path
/// cut off isn't refused, so nothing is answered), or when the query is too long
/// to split.
fn classify_batch(places: &Places, asked: &[Vec<u8>]) -> anyhow::Result<Classified> {
    let deadline = Instant::now() + CLASSIFY_DEADLINE;
    let whole = classify(places, asked, CLASSIFY_DEADLINE);
    if whole.is_ok() || asked.len() < 2 || asked.len() > MAX_SPLIT {
        return whole;
    }
    let (mut ignored, mut learned, mut answered) = (BTreeSet::new(), vec![], false);
    for path in asked {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return whole;
        }
        match classify(places, std::slice::from_ref(path), left) {
            Ok((paths, directories)) => {
                answered = true;
                ignored.extend(paths);
                learned.extend(directories);
            }
            Err(_) if Instant::now() >= deadline => return whole,
            Err(_) => {
                ignored.insert(path.clone());
            }
        }
    }
    if answered {
        Ok((ignored, learned))
    } else {
        whole
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use notify::event::{AccessKind, CreateKind, DataChange, MetadataKind, RemoveKind};
    use std::process::Command;

    fn git(dir: &Path, args: &[&str]) {
        let status = Command::new(crate::platform::git())
            .args(args)
            .current_dir(dir)
            .env_remove("GIT_DIR")
            .status()
            .unwrap();
        assert!(status.success());
    }

    /// A repository with an ignored `build/`, `*.log`, and one tracked file.
    fn repository() -> (tempfile::TempDir, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        git(&root, &["init", "-q"]);
        std::fs::write(root.join(".gitignore"), "build/\n*.log\n").unwrap();
        std::fs::write(root.join("README.md"), "hello\n").unwrap();
        git(&root, &["add", "-A"]);
        git(
            &root,
            &[
                "-c",
                "user.email=a@b",
                "-c",
                "user.name=t",
                "commit",
                "-qm",
                "x",
            ],
        );
        (dir, root)
    }

    fn event(kind: EventKind, root: &Path, paths: &[&str]) -> notify::Result<Event> {
        let mut event = Event::new(kind);
        for path in paths {
            event = event.add_path(root.join(path));
        }
        Ok(event)
    }

    fn write() -> EventKind {
        EventKind::Modify(ModifyKind::Data(DataChange::Content))
    }

    /// Polls until `until` holds for the observations so far, or `seconds` pass.
    fn collect(
        watcher: &mut Watcher,
        seconds: u64,
        until: impl Fn(&[Metadata]) -> bool,
    ) -> Vec<Metadata> {
        let deadline = Instant::now() + Duration::from_secs(seconds);
        let mut out = vec![];
        while Instant::now() < deadline && !until(&out) {
            out.extend(watcher.poll());
            std::thread::sleep(Duration::from_millis(20));
        }
        out
    }

    fn edits(events: &[Metadata]) -> Vec<String> {
        files(events, WRITE)
    }

    fn removals(events: &[Metadata]) -> Vec<String> {
        files(events, REMOVE)
    }

    fn files(events: &[Metadata], value: &str) -> Vec<String> {
        events
            .iter()
            .filter(|e| e.kind == "edit" && e.value == value)
            .map(|e| {
                let raw = base64::Engine::decode(
                    &base64::engine::general_purpose::STANDARD,
                    e.file_id.as_ref().unwrap(),
                )
                .unwrap();
                String::from_utf8(raw).unwrap()
            })
            .collect()
    }

    #[test]
    fn writes_coalesce_per_window_and_only_files_that_count_are_edits() {
        let (_dir, root) = repository();
        std::fs::create_dir_all(root.join("build")).unwrap();
        std::fs::create_dir_all(root.join("src")).unwrap();
        std::fs::create_dir_all(root.join("vendor/inner/.git")).unwrap();
        for file in ["src/a.rs", "build/out.o", "app.log", "vendor/inner/x.rs"] {
            std::fs::write(root.join(file), "x").unwrap();
        }
        std::os::unix::fs::symlink(root.join("README.md"), root.join("link.md")).unwrap();
        let common = root.join(".git");
        let mut watcher = Watcher::detached(&root, &common);
        let shared = Arc::clone(&watcher.shared);
        // Three writes to one file and the rest in one window.
        for _ in 0..3 {
            observe(&shared, &root, event(write(), &root, &["src/a.rs"]));
        }
        observe(
            &shared,
            &root,
            event(
                EventKind::Create(CreateKind::File),
                &root,
                &[
                    "build/out.o",
                    "app.log",
                    "vendor/inner/x.rs",
                    "link.md",
                    "gone.txt",
                    ".git/index",
                ],
            ),
        );
        observe(
            &shared,
            &root,
            event(EventKind::Access(AccessKind::Any), &root, &["README.md"]),
        );
        observe(
            &shared,
            &root,
            event(
                EventKind::Modify(ModifyKind::Metadata(MetadataKind::Any)),
                &root,
                &["README.md"],
            ),
        );
        observe(
            &shared,
            &root,
            event(EventKind::Remove(RemoveKind::File), &root, &["README.md"]),
        );
        let seen = collect(&mut watcher, 5, |e| !edits(e).is_empty());
        std::thread::sleep(Duration::from_millis(600));
        let seen: Vec<Metadata> = seen.into_iter().chain(watcher.poll()).collect();
        assert_eq!(seen[0].kind, "observer_state");
        assert_eq!(seen[0].value, "available");
        // A remove event for a file still there (replaced) is a write (SK2c).
        assert_eq!(edits(&seen), ["README.md", "src/a.rs"], "{seen:?}");
        // A path created then gone before it was ever reported written isn't a
        // removal (SK2c review: an atomic save's temporary file).
        assert!(removals(&seen).is_empty(), "{seen:?}");
        // A later write in a new window is a new edit.
        observe(
            &shared,
            &root,
            event(write(), &root, &["src/a.rs", "README.md"]),
        );
        let again = collect(&mut watcher, 5, |e| edits(e).len() >= 2);
        assert_eq!(edits(&again), ["README.md", "src/a.rs"]);
    }

    #[test]
    fn the_rate_cap_reports_one_gap_per_episode_and_recovers() {
        let (_dir, root) = repository();
        let names: Vec<String> = (0..40).map(|i| format!("f{i:02}.txt")).collect();
        for name in &names {
            std::fs::write(root.join(name), "x").unwrap();
        }
        let mut watcher = Watcher::detached(&root, &root.join(".git"));
        let shared = Arc::clone(&watcher.shared);
        let refs: Vec<&str> = names.iter().map(String::as_str).collect();
        observe(&shared, &root, event(write(), &root, &refs));
        let seen = collect(&mut watcher, 5, |e| {
            e.iter().any(|m| m.kind == "observer_gap")
        });
        std::thread::sleep(Duration::from_millis(400));
        let seen: Vec<Metadata> = seen.into_iter().chain(watcher.poll()).collect();
        assert_eq!(edits(&seen).len(), RATE_LIMIT);
        assert_eq!(
            seen.iter()
                .filter(|m| m.kind == "observer_gap" && m.value == "tracking_limit")
                .count(),
            1
        );
        // After a full second under the cap, a single write arrives.
        std::thread::sleep(Duration::from_millis(1200));
        observe(&shared, &root, event(write(), &root, &["f00.txt"]));
        let later = collect(&mut watcher, 5, |e| !edits(e).is_empty());
        assert_eq!(edits(&later), ["f00.txt"]);
        assert!(!later.iter().any(|m| m.kind == "observer_gap"));
    }

    #[test]
    fn a_second_burst_after_a_quiet_second_reports_its_own_gap() {
        let (_dir, root) = repository();
        let names: Vec<String> = (0..40).map(|i| format!("f{i:02}.txt")).collect();
        for name in &names {
            std::fs::write(root.join(name), "x").unwrap();
        }
        let mut watcher = Watcher::detached(&root, &root.join(".git"));
        let shared = Arc::clone(&watcher.shared);
        let refs: Vec<&str> = names.iter().map(String::as_str).collect();
        let gaps = |seen: &[Metadata]| {
            seen.iter()
                .filter(|m| m.kind == "observer_gap" && m.value == "tracking_limit")
                .count()
        };
        observe(&shared, &root, event(write(), &root, &refs));
        let first = collect(&mut watcher, 5, |e| gaps(e) == 1);
        assert_eq!(gaps(&first), 1, "{first:?}");
        // No batch in between: the quiet second alone ends the episode.
        std::thread::sleep(Duration::from_millis(1300));
        let quiet = watcher.poll();
        assert_eq!(gaps(&quiet), 0);
        observe(&shared, &root, event(write(), &root, &refs));
        let second = collect(&mut watcher, 5, |e| gaps(e) == 1);
        assert_eq!(gaps(&second), 1, "{second:?}");
        assert_eq!(edits(&second).len(), RATE_LIMIT);
    }

    #[test]
    fn a_path_git_refuses_alone_never_drops_the_rest_of_its_batch() {
        let (_dir, root) = repository();
        let head = Command::new(crate::platform::git())
            .args(["rev-parse", "HEAD"])
            .current_dir(&root)
            .output()
            .unwrap();
        let head = String::from_utf8(head.stdout).unwrap();
        // A gitlink never checked out (an empty folder, as in a new workspace),
        // with no `.gitmodules` entry; and a stale `.gitmodules` entry naming a
        // tracked folder, which must hide nothing.
        git(
            &root,
            &[
                "update-index",
                "--add",
                "--cacheinfo",
                &format!("160000,{},emb", head.trim()),
            ],
        );
        std::fs::write(
            root.join(".gitmodules"),
            "[submodule \"src\"]\n\tpath = src\n",
        )
        .unwrap();
        std::fs::create_dir_all(root.join("emb")).unwrap();
        std::fs::create_dir_all(root.join("src")).unwrap();
        std::fs::create_dir_all(root.join("real")).unwrap();
        std::os::unix::fs::symlink(root.join("real"), root.join("linked")).unwrap();
        for file in ["emb/x.c", "src/a.rs", "real/b.rs", "new.txt"] {
            std::fs::write(root.join(file), "x").unwrap();
        }
        let mut watcher = Watcher::detached(&root, &root.join(".git"));
        let shared = Arc::clone(&watcher.shared);
        observe(
            &shared,
            &root,
            event(
                write(),
                &root,
                &["emb/x.c", "linked/b.rs", "src/a.rs", "new.txt"],
            ),
        );
        let seen = collect(&mut watcher, 5, |e| edits(e).len() >= 2);
        std::thread::sleep(Duration::from_millis(400));
        let seen: Vec<Metadata> = seen.into_iter().chain(watcher.poll()).collect();
        assert_eq!(edits(&seen), ["new.txt", "src/a.rs"], "{seen:?}");
        assert!(!seen.iter().any(|m| m.kind == "observer_gap"), "{seen:?}");
        // Answered once: the refused path is cached, not asked again.
        assert_eq!(shared.lock().cache.get(b"emb/x.c".as_slice()), Some(&true));
    }

    #[test]
    fn pending_overflow_is_a_tracking_limit_and_errors_end_availability() {
        let (_dir, root) = repository();
        let mut watcher = Watcher::detached(&root, &root.join(".git"));
        let shared = Arc::clone(&watcher.shared);
        let names: Vec<String> = (0..MAX_PENDING + 5)
            .map(|i| format!("missing/{i}"))
            .collect();
        let refs: Vec<&str> = names.iter().map(String::as_str).collect();
        observe(&shared, &root, event(write(), &root, &refs));
        let seen = collect(&mut watcher, 5, |e| {
            e.iter().any(|m| m.kind == "observer_gap")
        });
        assert!(seen.iter().any(|m| m.value == "tracking_limit"), "{seen:?}");
        assert!(edits(&seen).is_empty(), "missing files have no identity");
        // A rescan flips availability around the next batch.
        observe(
            &shared,
            &root,
            Ok(Event::new(EventKind::Any).set_flag(notify::event::Flag::Rescan)),
        );
        let flipped = collect(&mut watcher, 5, |e| {
            e.iter().filter(|m| m.kind == "observer_state").count() >= 2
        });
        let states: Vec<&str> = flipped
            .iter()
            .filter(|m| m.kind == "observer_state")
            .map(|m| m.value.as_str())
            .collect();
        assert_eq!(states, ["unavailable", "available"]);
        // A watcher error: unavailable for good.
        observe(&shared, &root, Err(notify::Error::generic("boom")));
        let failed = collect(&mut watcher, 5, |e| {
            e.iter().any(|m| m.value == "unavailable")
        });
        assert!(failed
            .iter()
            .any(|m| m.kind == "observer_state" && m.value == "unavailable"));
        std::fs::write(root.join("README.md"), "later").unwrap();
        observe(&shared, &root, event(write(), &root, &["README.md"]));
        std::thread::sleep(Duration::from_millis(600));
        assert!(edits(&watcher.poll()).is_empty(), "nothing after a failure");
    }

    #[test]
    fn a_failed_classification_drops_its_batch_once_noted() {
        let (_dir, root) = repository();
        std::fs::write(root.join("new.txt"), "x").unwrap();
        // The wrong common directory: check-ignore's identity check fails.
        let other = tempfile::tempdir().unwrap();
        let mut watcher = Watcher::detached(&root, other.path());
        let shared = Arc::clone(&watcher.shared);
        observe(&shared, &root, event(write(), &root, &["new.txt"]));
        let seen = collect(&mut watcher, 5, |e| {
            e.iter().any(|m| m.kind == "observer_gap")
        });
        assert!(seen.iter().any(|m| m.value == "queue_pressure"), "{seen:?}");
        assert!(edits(&seen).is_empty());
    }

    #[test]
    fn stopping_never_waits_for_the_worker() {
        let (_dir, root) = repository();
        let watcher = Watcher::detached(&root, &root.join(".git"));
        let shared = Arc::clone(&watcher.shared);
        observe(&shared, &root, event(write(), &root, &["README.md"]));
        let started = Instant::now();
        drop(watcher);
        assert!(started.elapsed() < Duration::from_millis(100));
    }

    #[test]
    fn an_announced_save_is_not_an_edit_once_and_temporary_files_never_are() {
        let (_dir, root) = repository();
        std::fs::write(root.join(".noon-write-0123"), "x").unwrap();
        let mut watcher = Watcher::detached(&root, &root.join(".git"));
        let shared = Arc::clone(&watcher.shared);
        let readme =
            base64::Engine::encode(&base64::engine::general_purpose::STANDARD, b"README.md");
        watcher.expect_own_write(readme.clone(), Instant::now() + Duration::from_secs(5));
        // An expired announcement is forgotten.
        watcher.expect_own_write("eA==".into(), Instant::now());
        observe(
            &shared,
            &root,
            event(write(), &root, &["README.md", ".noon-write-0123"]),
        );
        std::thread::sleep(Duration::from_millis(600));
        let first: Vec<Metadata> = collect(&mut watcher, 1, |_| false);
        assert!(edits(&first).is_empty(), "{first:?}");
        assert!(watcher.own_writes.is_empty());
        // The next write is counted again.
        observe(&shared, &root, event(write(), &root, &["README.md"]));
        let again = collect(&mut watcher, 5, |e| !edits(e).is_empty());
        assert_eq!(edits(&again), ["README.md"]);
        // Bounded.
        for index in 0..100 {
            watcher.expect_own_write(format!("{index}"), Instant::now() + Duration::from_secs(5));
        }
        assert_eq!(watcher.own_writes.len(), MAX_OWN_WRITES);
    }

    #[test]
    fn os_and_editor_clutter_is_never_an_edit() {
        // P0.7: Finder's and editors' files move no agent and show no one Working.
        let (_dir, root) = repository();
        let clutter = [
            ".DS_Store",
            ".README.md.swp",
            "README.md~",
            "._README.md",
            "UserInterfaceState.xcuserstate.sb-f731e2ea-a1B2c3",
        ];
        for name in clutter {
            std::fs::write(root.join(name), "x").unwrap();
        }
        let mut watcher = Watcher::detached(&root, &root.join(".git"));
        let shared = Arc::clone(&watcher.shared);
        observe(&shared, &root, event(write(), &root, &clutter));
        std::thread::sleep(Duration::from_millis(600));
        let quiet: Vec<Metadata> = collect(&mut watcher, 1, |_| false);
        assert!(edits(&quiet).is_empty(), "{quiet:?}");
        observe(&shared, &root, event(write(), &root, &["README.md"]));
        let real = collect(&mut watcher, 5, |e| !edits(e).is_empty());
        assert_eq!(edits(&real), ["README.md"]);
    }

    #[test]
    fn a_file_deleted_or_renamed_away_is_a_removal() {
        // SK2c: a file created and deleted between two Git status samples
        // must leave its task's overlay. Only paths reported written count.
        let (_dir, root) = repository();
        std::fs::create_dir_all(root.join("src")).unwrap();
        for file in ["src/kept.rs", "src/old.rs", "src/moved.rs"] {
            std::fs::write(root.join(file), "x").unwrap();
        }
        let mut watcher = Watcher::detached(&root, &root.join(".git"));
        let shared = Arc::clone(&watcher.shared);
        observe(
            &shared,
            &root,
            event(write(), &root, &["src/old.rs", "src/moved.rs"]),
        );
        let seen = collect(&mut watcher, 5, |e| edits(e).len() >= 2);
        assert_eq!(edits(&seen), ["src/moved.rs", "src/old.rs"], "{seen:?}");
        for file in ["src/kept.rs", "src/old.rs", "src/moved.rs"] {
            std::fs::remove_file(root.join(file)).unwrap();
        }
        // `kept.rs` was never reported written: Git status's to report.
        observe(
            &shared,
            &root,
            event(
                EventKind::Remove(RemoveKind::File),
                &root,
                &["src/old.rs", "src/kept.rs"],
            ),
        );
        observe(
            &shared,
            &root,
            event(
                EventKind::Modify(ModifyKind::Name(notify::event::RenameMode::From)),
                &root,
                &["src/moved.rs"],
            ),
        );
        observe(
            &shared,
            &root,
            event(EventKind::Remove(RemoveKind::File), &root, &[".git/index"]),
        );
        let seen = collect(&mut watcher, 5, |e| removals(e).len() >= 2);
        assert_eq!(removals(&seen), ["src/moved.rs", "src/old.rs"], "{seen:?}");
        assert!(edits(&seen).is_empty(), "{seen:?}");
        assert!(valid("edit", REMOVE) && valid("edit", WRITE) && !valid("edit", "delete"));
    }

    #[test]
    fn an_atomic_save_s_temporary_file_is_never_a_removal() {
        // SK2c review: a save written beside its target and renamed over it
        // is one write, no removal (and so no share of the rate cap).
        let (_dir, root) = repository();
        std::fs::create_dir_all(root.join("src")).unwrap();
        std::fs::write(root.join("src/x.rs"), "new").unwrap();
        let mut watcher = Watcher::detached(&root, &root.join(".git"));
        let shared = Arc::clone(&watcher.shared);
        observe(
            &shared,
            &root,
            event(
                EventKind::Create(CreateKind::File),
                &root,
                &["src/.x.rs.tmp.123"],
            ),
        );
        observe(
            &shared,
            &root,
            event(
                EventKind::Modify(ModifyKind::Name(notify::event::RenameMode::From)),
                &root,
                &["src/.x.rs.tmp.123"],
            ),
        );
        observe(
            &shared,
            &root,
            event(
                EventKind::Modify(ModifyKind::Name(notify::event::RenameMode::To)),
                &root,
                &["src/x.rs"],
            ),
        );
        let seen = collect(&mut watcher, 5, |e| !edits(e).is_empty());
        std::thread::sleep(Duration::from_millis(600));
        let seen: Vec<Metadata> = seen.into_iter().chain(watcher.poll()).collect();
        assert_eq!(edits(&seen), ["src/x.rs"], "{seen:?}");
        assert!(removals(&seen).is_empty(), "{seen:?}");
    }

    #[test]
    fn the_vocabulary_is_closed() {
        assert!(valid("edit", "write") && !valid("edit", "read"));
        assert!(valid("observer_state", "available") && valid("observer_state", "unavailable"));
        assert!(valid("observer_gap", "tracking_limit") && valid("observer_gap", "queue_pressure"));
        assert!(
            !valid("observer_gap", "packet_limit")
                && !valid("read", "write")
                && !valid("search", "write")
        );
    }
}
