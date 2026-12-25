//! SM13.1: refresh on change. Once a project's map has been refreshed, a native
//! watcher on its repository and Git directory collects hints; the control loop
//! turns settled hints into a refresh, and reconciles periodically. Hints only
//! decide *when* to look: the worker re-reads the repository and the publication
//! is identical when nothing that matters changed.
//!
//! A worktree path is a hint unless repository-local ignore rules ignore it, the
//! same rules the inventory uses: ignored output (`node_modules/`, `app.log`, a
//! SQLite journal) never starts a run. A classifier thread asks
//! `git check-ignore` about new paths and their parent directories, off the
//! control loop, and caches the answers by exact path; directories found ignored
//! (and holding no tracked files) silence everything below them. An ignore-rule
//! change, or a change to the index or HEAD (the tracked set), clears what was
//! learned. In the Git directory only this checkout's
//! control files count. Anything missed is caught by reconciliation.
use crate::watch_events;
use crate::watch_events::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use std::collections::{BTreeSet, HashMap};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

/// Quiet time after the last hint, and the longest a burst may delay a run.
pub const DEBOUNCE: Duration = Duration::from_millis(150);
pub const SETTLE: Duration = Duration::from_secs(1);
/// Hint-driven runs of one project start at most this long after the last ended.
pub const MIN_INTERVAL: Duration = Duration::from_secs(5);
/// Reconciliation: with a working watcher, and after it lost events or could not start.
pub const RECONCILE: Duration = Duration::from_secs(300);
pub const RECONCILE_LOST: Duration = Duration::from_secs(60);
/// Classification bounds: unclassified paths waiting, cached answers, learned
/// ignored directories, one batch's query bytes, and its Git deadline.
const MAX_PENDING: usize = 4096;
const MAX_CACHE: usize = 16_384;
const MAX_IGNORED_DIRS: usize = 4096;
const MAX_QUERY_BYTES: usize = 1024 * 1024;
const CLASSIFY_DEADLINE: Duration = Duration::from_secs(10);
const NO_EXCLUDES: [&str; 2] = ["-c", "core.excludesFile=/dev/null"];

/// Debug-only overrides for the live tests (milliseconds).
fn interval(name: &str, default: Duration) -> Duration {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var(name).ok().and_then(|v| v.parse::<u64>().ok()) {
        return Duration::from_millis(ms.max(50));
    }
    let _ = name;
    default
}

pub fn min_interval() -> Duration {
    interval("ATLAS_ARCHITECTURE_MIN_INTERVAL_MS", MIN_INTERVAL)
}

#[derive(Default)]
struct State {
    dirty: bool,
    first: Option<Instant>,
    last: Option<Instant>,
    /// The watcher reported an error or dropped events since the last run started.
    lost: bool,
    /// Directories ignored by repository-local rules that hold no tracked file.
    ignored_dirs: BTreeSet<Vec<u8>>,
    /// Roots of nested repositories (submodules, untracked repositories). The
    /// inventory never looks inside them, so nothing below one is a change.
    nested_dirs: BTreeSet<Vec<u8>>,
    /// Bumped whenever ignore rules or the tracked set may have changed; answers
    /// computed before a bump are discarded.
    epoch: u64,
    /// Exact path → ignored.
    cache: HashMap<Vec<u8>, bool>,
    pending: BTreeSet<Vec<u8>>,
    /// More paths arrived than [`MAX_PENDING`]: count the burst as a change.
    overflow: bool,
    classifying: bool,
    /// No classifier thread: every unclassified path counts.
    unclassified: bool,
    stopped: bool,
}

impl State {
    fn mark(&mut self) {
        let now = Instant::now();
        self.dirty = true;
        self.first.get_or_insert(now);
        self.last = Some(now);
    }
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
}

impl Shared {
    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|p| p.into_inner())
    }
}

/// Where hints come from: the worktree, the common Git directory, and a linked
/// worktree's own Git directory. Shared with the workspace write watcher (AM4).
#[derive(Clone)]
pub(crate) struct Places {
    root: PathBuf,
    common: PathBuf,
    own: Option<PathBuf>,
}

impl Places {
    /// The branch HEAD names (`refs/heads/…`), read when a ref changes.
    fn checked_out(&self) -> Option<Vec<u8>> {
        let head = self.own.as_ref().unwrap_or(&self.common).join("HEAD");
        let mut text = Vec::new();
        std::io::Read::read_to_end(
            &mut std::io::Read::take(std::fs::File::open(head).ok()?, 4096),
            &mut text,
        )
        .ok()?;
        Some(text.strip_prefix(b"ref: ")?.trim_ascii().to_vec())
    }

    pub(crate) fn new(root: &Path, common: &Path) -> Places {
        Places {
            root: root.to_path_buf(),
            common: common.to_path_buf(),
            own: own_git_dir(root),
        }
    }
}

pub struct Watch {
    watcher: Option<RecommendedWatcher>,
    shared: Arc<Shared>,
}

/// Whether one of `raw`'s parent directories is in `set`.
pub(crate) fn below_any(set: &BTreeSet<Vec<u8>>, raw: &[u8]) -> bool {
    !set.is_empty()
        && raw
            .iter()
            .enumerate()
            .any(|(i, b)| *b == b'/' && set.contains(&raw[..i]))
}

pub(crate) fn under_ignored(ignored: &BTreeSet<Vec<u8>>, raw: &[u8]) -> bool {
    below_any(ignored, raw) || ignored.contains(raw)
}

/// The nested repository `raw` is inside (a parent directory holding `.git`),
/// memoizing both answers per batch.
pub(crate) fn nested_root(
    root: &Path,
    raw: &[u8],
    nested: &mut BTreeSet<Vec<u8>>,
    plain: &mut BTreeSet<Vec<u8>>,
) -> bool {
    for (i, b) in raw.iter().enumerate() {
        if *b != b'/' {
            continue;
        }
        let parent = &raw[..i];
        if nested.contains(parent) {
            return true;
        }
        if plain.contains(parent) {
            continue;
        }
        let marker = root.join(std::ffi::OsStr::from_bytes(parent)).join(".git");
        if std::fs::symlink_metadata(marker).is_ok() {
            nested.insert(parent.to_vec());
            return true;
        }
        plain.insert(parent.to_vec());
    }
    false
}

pub(crate) fn under(directory: &[u8], path: &[u8]) -> bool {
    path.starts_with(directory) && path.get(directory.len()) == Some(&b'/')
}

pub(crate) fn file_name(raw: &[u8]) -> &[u8] {
    raw.rsplit(|b| *b == b'/').next().unwrap_or(raw)
}

fn observe(shared: &Shared, places: &Places, result: watch_events::Result<Event>) {
    let mut state = shared.lock();
    let event = match result {
        Ok(event) => event,
        Err(_) => {
            state.lost = true;
            state.mark();
            return;
        }
    };
    if event.need_rescan() {
        state.lost = true;
        state.mark();
    }
    if matches!(event.kind, EventKind::Access(_)) {
        return;
    }
    let mut queued = false;
    for path in &event.paths {
        // This checkout's own Git directory (a linked worktree): HEAD and index.
        if let Some(relative) = places
            .own
            .as_ref()
            .and_then(|own| path.strip_prefix(own).ok())
        {
            if matches!(relative.as_os_str().as_bytes(), b"HEAD" | b"index") {
                // The tracked set may have changed (`git add -f`, a checkout).
                state.forget_rules();
                state.mark();
            }
            continue;
        }
        if let Ok(relative) = path.strip_prefix(&places.common) {
            let raw = relative.as_os_str().as_bytes();
            if raw == b"info/exclude" || (places.own.is_none() && matches!(raw, b"HEAD" | b"index"))
            {
                // Ignore rules or the tracked set may have changed.
                state.forget_rules();
                state.mark();
            } else if matches!(raw, b"config" | b"packed-refs")
                || (raw.starts_with(b"refs/heads/") && places.checked_out().as_deref() == Some(raw))
            {
                // Objects, logs, remote refs, other branches (each Atlas session has
                // one) and other worktrees do not change this map.
                state.mark();
            }
            continue;
        }
        let Ok(relative) = path.strip_prefix(&places.root) else {
            continue;
        };
        let raw = relative.as_os_str().as_bytes();
        if raw.is_empty() || raw == b".git" || raw.starts_with(b".git/") {
            continue;
        }
        // P0.7: the inventory never lists OS or editor clutter, so it never
        // starts a run.
        if super::inventory::is_clutter(raw) {
            continue;
        }
        if under_ignored(&state.ignored_dirs, raw) || below_any(&state.nested_dirs, raw) {
            continue;
        }
        // A nested repository's root goes to the classifier, which checks its `.git`.
        if state.nested_dirs.contains(raw) {
            state.pending.insert(raw.to_vec());
            queued = true;
            continue;
        }
        if file_name(raw) == b".gitignore" {
            state.forget_rules();
            state.mark();
            continue;
        }
        match state.cache.get(raw) {
            Some(true) => {}
            Some(false) => state.mark(),
            None if state.unclassified => state.mark(),
            None if state.pending.len() >= MAX_PENDING => state.overflow = true,
            None => {
                state.pending.insert(raw.to_vec());
                queued = true;
            }
        }
    }
    if queued || state.overflow {
        shared.wake.notify_one();
    }
}

/// `paths` and their parent directories, shallowest first, within the query
/// budget. Paths left out are returned separately (they count as changes).
pub(crate) fn query(paths: &BTreeSet<Vec<u8>>) -> (Vec<Vec<u8>>, Vec<Vec<u8>>) {
    let mut wanted = BTreeSet::new();
    for path in paths {
        for (i, b) in path.iter().enumerate() {
            if *b == b'/' {
                wanted.insert(path[..i].to_vec());
            }
        }
        wanted.insert(path.clone());
    }
    let mut sorted: Vec<Vec<u8>> = wanted.into_iter().collect();
    sorted.sort_by_key(|p| (p.iter().filter(|b| **b == b'/').count(), p.clone()));
    let mut total = 0;
    let mut asked = vec![];
    let mut rest = vec![];
    for path in sorted {
        total += path.len() + 1;
        // A leading `:` would be read as pathspec magic; such paths just count.
        if total <= MAX_QUERY_BYTES && !path.starts_with(b":") {
            asked.push(path);
        } else if paths.contains(&path) {
            rest.push(path);
        }
    }
    (asked, rest)
}

pub(crate) type Classified = (BTreeSet<Vec<u8>>, Vec<Vec<u8>>);

/// The ignored paths among `asked`, and the ignored directories that hold no
/// tracked file (only those are learned: a force-added file inside an ignored
/// directory is in the inventory). Git gets `deadline` for the whole answer.
pub(crate) fn classify(
    places: &Places,
    asked: &[Vec<u8>],
    deadline: Duration,
) -> anyhow::Result<Classified> {
    let git = super::inventory::reader(&places.root, &places.common, Instant::now() + deadline)?;
    let input = asked
        .iter()
        .flat_map(|p| p.iter().copied().chain([0]))
        .collect();
    let (bytes, truncated): (Vec<u8>, bool) = git.check_ignore(input, MAX_QUERY_BYTES + 4096)?;
    anyhow::ensure!(!truncated, "check-ignore output truncated");
    let ignored: BTreeSet<Vec<u8>> = bytes
        .split(|b| *b == 0)
        .filter(|p| !p.is_empty())
        .map(<[u8]>::to_vec)
        .collect();
    let directories: Vec<&Vec<u8>> = ignored
        .iter()
        .filter(|p| {
            std::fs::symlink_metadata(places.root.join(std::ffi::OsStr::from_bytes(p)))
                .is_ok_and(|m| m.is_dir())
        })
        .collect();
    let names: Vec<&str> = directories
        .iter()
        .filter_map(|d| std::str::from_utf8(d).ok())
        .collect();
    let mut learned = vec![];
    if !names.is_empty() {
        let mut args = vec![NO_EXCLUDES[0], NO_EXCLUDES[1], "ls-files", "-z", "--"];
        args.extend(&names);
        let (_, listed, truncated) = git.status_bytes(&args, 64 * 1024)?;
        // A listing too long to read learns nothing; undecodable names are skipped.
        if !truncated {
            let tracked: Vec<&[u8]> = listed
                .split(|b| *b == 0)
                .filter(|p| !p.is_empty())
                .collect();
            learned = names
                .iter()
                .map(|n| n.as_bytes())
                .filter(|d| !tracked.iter().any(|file| under(d, file)))
                .map(<[u8]>::to_vec)
                .collect();
        }
    }
    Ok((ignored, learned))
}

fn classifier(shared: Arc<Shared>, places: Places) {
    loop {
        {
            let mut state = shared.lock();
            while state.pending.is_empty() && !state.overflow && !state.stopped {
                state = shared.wake.wait(state).unwrap_or_else(|p| p.into_inner());
            }
            if state.stopped {
                return;
            }
            state.classifying = true;
        }
        // Coalesce a burst into one Git call.
        std::thread::sleep(DEBOUNCE);
        let (batch, overflow, epoch, known) = {
            let mut state = shared.lock();
            if state.stopped {
                return;
            }
            (
                std::mem::take(&mut state.pending),
                std::mem::take(&mut state.overflow),
                state.epoch,
                state.nested_dirs.clone(),
            )
        };
        // Paths inside nested repositories are not changes and are never asked
        // about (check-ignore refuses them). A known root whose `.git` is gone is
        // forgotten.
        let mut nested = known.clone();
        let mut plain = BTreeSet::new();
        let gone: Vec<Vec<u8>> = batch
            .iter()
            .filter(|p| known.contains(*p))
            .filter(|p| {
                std::fs::symlink_metadata(
                    places
                        .root
                        .join(std::ffi::OsStr::from_bytes(p))
                        .join(".git"),
                )
                .is_err()
            })
            .cloned()
            .collect();
        for root in &gone {
            nested.remove(root);
        }
        let inside: Vec<bool> = batch
            .iter()
            .map(|p| nested_root(&places.root, p, &mut nested, &mut plain))
            .collect();
        // A nested root itself counts only once its `.git` is gone (above).
        let batch: BTreeSet<Vec<u8>> = batch
            .into_iter()
            .zip(inside)
            .filter(|(p, inside)| !inside && !nested.contains(p))
            .map(|(p, _)| p)
            .collect();
        let (asked, rest) = query(&batch);
        let result = if asked.is_empty() {
            Ok((BTreeSet::new(), vec![]))
        } else {
            classify(&places, &asked, CLASSIFY_DEADLINE)
        };
        let mut state = shared.lock();
        state.classifying = false;
        for root in &gone {
            state.nested_dirs.remove(root);
        }
        if state.epoch != epoch {
            // The rules changed meanwhile (already counted as a change): drop
            // these answers; the paths are asked again when next seen.
            continue;
        }
        for root in nested {
            if state.nested_dirs.len() < MAX_IGNORED_DIRS {
                state.nested_dirs.insert(root);
            }
        }
        match result {
            Ok((ignored, learned)) => {
                if state.cache.len() + batch.len() > MAX_CACHE {
                    state.cache.clear();
                }
                let mut changed = overflow || !rest.is_empty();
                for path in &batch {
                    let is_ignored =
                        ignored.contains(path) || learned.iter().any(|d| under(d, path));
                    state.cache.insert(path.clone(), is_ignored);
                    changed |= !is_ignored;
                }
                for directory in learned {
                    if state.ignored_dirs.len() < MAX_IGNORED_DIRS {
                        state.ignored_dirs.insert(directory);
                    }
                }
                if changed {
                    state.mark();
                }
            }
            // A failed classification counts the batch as a change.
            Err(_) => state.mark(),
        }
    }
}

/// A linked worktree's Git directory, from its `.git` file.
pub(crate) fn own_git_dir(root: &Path) -> Option<PathBuf> {
    let marker = root.join(".git");
    if !std::fs::symlink_metadata(&marker).ok()?.is_file() {
        return None;
    }
    let mut text = String::new();
    std::io::Read::read_to_string(
        &mut std::io::Read::take(std::fs::File::open(&marker).ok()?, 4096),
        &mut text,
    )
    .ok()?;
    let path = PathBuf::from(text.strip_prefix("gitdir:")?.trim());
    let path = if path.is_absolute() {
        path
    } else {
        root.join(path)
    };
    path.canonicalize().ok()
}

fn retire_watcher(watcher: RecommendedWatcher) {
    let _ = std::thread::Builder::new()
        .name("atlas-architecture-unwatch".into())
        .spawn(move || drop(watcher));
}

impl Watch {
    /// Watches `root` and the Git directory `common`. A watcher that cannot start
    /// leaves the project on the shorter reconciliation interval.
    pub fn start(root: &Path, common: &Path) -> Watch {
        let mut watch = Self::detached(root, common);
        let places = Places::new(root, common);
        let shared = watch.shared.clone();
        let watcher =
            watch_events::recommended_watcher(move |result| observe(&shared, &places, result))
                .ok()
                .and_then(|mut watcher| {
                    if watcher.watch(root, RecursiveMode::Recursive).is_err()
                        || (!common.starts_with(root)
                            && watcher.watch(common, RecursiveMode::Recursive).is_err())
                    {
                        retire_watcher(watcher);
                        return None;
                    }
                    Some(watcher)
                });
        if watcher.is_none() {
            watch.shared.lock().lost = true;
        }
        watch.watcher = watcher;
        watch
    }

    /// The classifier without a native watcher (tests feed hints directly).
    fn detached(root: &Path, common: &Path) -> Watch {
        let shared = Arc::new(Shared {
            state: Mutex::new(State::default()),
            wake: Condvar::new(),
        });
        let worker = shared.clone();
        let places = Places::new(root, common);
        let spawned = std::thread::Builder::new()
            .name("atlas-architecture-hints".into())
            .spawn(move || classifier(worker, places));
        if spawned.is_err() {
            shared.lock().unclassified = true;
        }
        Watch {
            watcher: None,
            shared,
        }
    }

    /// Whether settled hints are waiting: quiet for [`DEBOUNCE`], or a burst
    /// older than [`SETTLE`].
    pub fn due(&self) -> bool {
        let state = self.shared.lock();
        state.dirty
            && (state.last.is_some_and(|l| l.elapsed() >= DEBOUNCE)
                || state.first.is_some_and(|f| f.elapsed() >= SETTLE))
    }

    /// A run is starting: it covers every hint so far and re-reads anything a
    /// lost event could have hidden.
    pub fn run_started(&self) {
        let mut state = self.shared.lock();
        state.dirty = false;
        state.first = None;
        state.last = None;
        state.lost = false;
    }

    pub fn reconcile_interval(&self) -> Duration {
        let lost = self.watcher.is_none() || self.shared.lock().lost;
        if lost {
            interval("ATLAS_ARCHITECTURE_RECONCILE_MS", RECONCILE_LOST)
        } else {
            interval("ATLAS_ARCHITECTURE_RECONCILE_MS", RECONCILE)
        }
    }

    /// Stops the classifier and drops the native watcher off the caller's thread:
    /// stopping an FSEvents stream may wait, and the control loop must not.
    pub fn retire(mut self) {
        if let Some(watcher) = self.watcher.take() {
            retire_watcher(watcher);
        }
    }
}

impl Drop for Watch {
    fn drop(&mut self) {
        {
            let mut state = self.shared.lock();
            state.stopped = true;
            state.pending.clear();
        }
        self.shared.wake.notify_all();
        if let Some(watcher) = self.watcher.take() {
            retire_watcher(watcher);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    fn git(root: &Path, args: &[&str]) {
        let status = Command::new(crate::platform::git())
            .current_dir(root)
            .args(args)
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .status()
            .unwrap();
        assert!(status.success(), "{args:?}");
    }

    fn hint(watch: &Watch, places: &Places, path: &Path) {
        let event = Event::new(EventKind::Modify(watch_events::event::ModifyKind::Any))
            .add_path(path.to_path_buf());
        observe(&watch.shared, places, Ok(event));
    }

    /// Waits for classification; returns (and clears) whether a change was seen.
    fn changed(watch: &Watch) -> bool {
        let deadline = Instant::now() + Duration::from_secs(10);
        loop {
            {
                let mut state = watch.shared.lock();
                if state.pending.is_empty() && !state.overflow && !state.classifying {
                    state.first = None;
                    state.last = None;
                    return std::mem::take(&mut state.dirty);
                }
            }
            assert!(Instant::now() < deadline, "classification did not finish");
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    #[test]
    fn os_and_editor_clutter_is_never_a_change() {
        // P0.7: with no ignore rules at all, Finder's and editors' files start no
        // run, and a source file beside them still does.
        let temp = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(temp.path().join("repo/src")).unwrap();
        let root = temp.path().join("repo").canonicalize().unwrap();
        git(&root, &["init", "-q", "-b", "main"]);
        let common = root.join(".git").canonicalize().unwrap();
        let watch = Watch::detached(&root, &common);
        let places = Places::new(&root, &common);
        for path in [
            ".DS_Store",
            "src/.DS_Store",
            "src/._main.py",
            "src/.main.py.swp",
            "src/#main.py#",
            "src/main.py~",
            "src/UserInterfaceState.xcuserstate.sb-f731e2ea-a1B2c3",
        ] {
            std::fs::write(root.join(path), "x").unwrap();
            hint(&watch, &places, &root.join(path));
        }
        assert!(!changed(&watch));
        assert!(watch.shared.lock().pending.is_empty() && watch.shared.lock().cache.is_empty());
        std::fs::write(root.join("src/main.py"), "x").unwrap();
        hint(&watch, &places, &root.join("src/main.py"));
        assert!(changed(&watch));
    }

    #[test]
    fn ignored_output_is_never_a_change_and_source_always_is() {
        let temp = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(temp.path().join("repo")).unwrap();
        let root = temp.path().join("repo").canonicalize().unwrap();
        git(&root, &["init", "-q", "-b", "main"]);
        std::fs::write(
            root.join(".gitignore"),
            "*.log\nnode_modules/\n.DS_Store\nvendor/\n*.sqlite3-journal\n",
        )
        .unwrap();
        for dir in ["src/pkg", "node_modules/a/c", "vendor", "logs"] {
            std::fs::create_dir_all(root.join(dir)).unwrap();
        }
        std::fs::write(root.join("src/main.py"), "x").unwrap();
        std::fs::write(root.join("vendor/keep.txt"), "x").unwrap();
        git(&root, &["add", ".gitignore", "src/main.py"]);
        git(&root, &["add", "-f", "vendor/keep.txt"]);
        git(
            &root,
            &[
                "-c",
                "user.email=a@b",
                "-c",
                "user.name=a",
                "commit",
                "-qm",
                "x",
            ],
        );
        let common = root.join(".git").canonicalize().unwrap();
        let watch = Watch::detached(&root, &common);
        let places = Places::new(&root, &common);
        let at = |p: &str| root.join(p);

        // Ignored output: a log, a transient journal, files in an ignored
        // directory, and folders holding only ignored files.
        for path in [
            "app.log",
            "db.sqlite3-journal",
            "node_modules/a/b.js",
            "src/pkg/.DS_Store",
            "logs/x.log",
        ] {
            std::fs::write(at(path), "x").unwrap();
            hint(&watch, &places, &at(path));
        }
        assert!(!changed(&watch));
        assert!(watch
            .shared
            .lock()
            .ignored_dirs
            .contains(b"node_modules".as_slice()));
        // Later output under the learned directory and a repeated log write are
        // answered without Git.
        hint(&watch, &places, &at("node_modules/a/c/d.js"));
        hint(&watch, &places, &at("app.log"));
        assert!(watch.shared.lock().pending.is_empty());
        assert!(!changed(&watch));
        // Source changes always count: beside ignored files, in a new directory,
        // and a force-added file inside an ignored directory.
        for path in [
            "src/pkg/new.py",
            "services/api.py",
            "vendor/keep.txt",
            "logs/README.md",
        ] {
            hint(&watch, &places, &at(path));
            assert!(changed(&watch), "{path}");
        }
        assert!(!watch
            .shared
            .lock()
            .ignored_dirs
            .contains(b"vendor".as_slice()));
        hint(&watch, &places, &at("vendor/build.tmp"));
        assert!(!changed(&watch), "an ignored file beside a tracked one");
        // A `.gitignore` inside an ignored directory is not a rule change.
        std::fs::create_dir_all(at("node_modules/pkg")).unwrap();
        hint(&watch, &places, &at("node_modules/pkg/.gitignore"));
        assert!(!changed(&watch));
        assert!(!watch.shared.lock().ignored_dirs.is_empty());
        // A rule change forgets what was learned and counts as a change.
        hint(&watch, &places, &at("src/.gitignore"));
        assert!(changed(&watch));
        assert!(watch.shared.lock().ignored_dirs.is_empty());

        // A submodule (an embedded repository added as a gitlink): nothing inside
        // it is a change, even beside ignored output in the same batch, and
        // check-ignore is never asked about it.
        std::fs::create_dir_all(at("vendor2/sub/src")).unwrap();
        git(&at("vendor2/sub"), &["init", "-q", "-b", "main"]);
        std::fs::write(at("vendor2/sub/a.c"), "x").unwrap();
        git(&at("vendor2/sub"), &["add", "a.c"]);
        git(
            &at("vendor2/sub"),
            &[
                "-c",
                "user.email=a@b",
                "-c",
                "user.name=a",
                "commit",
                "-qm",
                "x",
            ],
        );
        git(&root, &["add", "vendor2/sub"]);
        for path in ["vendor2/sub/server.log", "vendor2/sub/src/x.c", "app.log"] {
            std::fs::write(at(path), "x").unwrap();
            hint(&watch, &places, &at(path));
        }
        assert!(!changed(&watch));
        assert!(watch
            .shared
            .lock()
            .nested_dirs
            .contains(b"vendor2/sub".as_slice()));
        hint(&watch, &places, &at("vendor2/sub/src/y.c"));
        hint(&watch, &places, &at("vendor2/sub"));
        assert!(!changed(&watch), "the root of a present nested repository");
        // Once the nested repository is gone, its root is a change again.
        std::fs::remove_dir_all(at("vendor2/sub")).unwrap();
        hint(&watch, &places, &at("vendor2/sub"));
        assert!(changed(&watch));
        assert!(watch.shared.lock().nested_dirs.is_empty());

        // The Git directory: this checkout's control files only.
        for path in [
            "objects/ab/cdef",
            "logs/HEAD",
            "refs/remotes/origin/main",
            "refs/heads/atlas/session",
            "worktrees/w/HEAD",
            "worktrees/w/index",
            "FETCH_HEAD",
        ] {
            hint(&watch, &places, &common.join(path));
            assert!(!changed(&watch), "{path}");
        }
        for path in [
            "HEAD",
            "index",
            "refs/heads/main",
            "packed-refs",
            "config",
            "info/exclude",
        ] {
            hint(&watch, &places, &common.join(path));
            assert!(changed(&watch), "{path}");
        }

        // Settling, and a run's start.
        hint(&watch, &places, &at("src/main.py"));
        assert!(changed(&watch));
        hint(&watch, &places, &at("src/main.py"));
        assert!(!watch.due());
        std::thread::sleep(DEBOUNCE + Duration::from_millis(20));
        assert!(watch.due());
        watch.shared.lock().lost = true;
        watch.run_started();
        assert!(!watch.due() && !watch.shared.lock().lost);
        watch.retire();
    }
}
