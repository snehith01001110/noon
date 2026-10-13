//! SM13.1: refresh on change. Once a project's map has been requested, a native
//! watcher on its repository and Git directory collects hints; the control loop
//! turns settled hints into a refresh, and reconciles periodically. Hints only
//! decide *when* to look: the worker re-reads the repository and the publication
//! is identical when nothing that matters changed.
//!
//! Every worktree path is a hint except Git internals and paths under a
//! directory the last run found ignored by repository-local rules
//! (`node_modules/`, `target/`): ignored output never enters the inventory, so
//! once a run has seen it, it never starts another. In the Git directory only
//! control files count (HEAD, index, config, refs). Anything missed is caught
//! by reconciliation.
use notify::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use std::collections::BTreeSet;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Quiet time after the last hint, and the longest a burst may delay a run.
pub const DEBOUNCE: Duration = Duration::from_millis(150);
pub const SETTLE: Duration = Duration::from_secs(1);
/// Hint-driven runs of one project start at most this often.
pub const MIN_INTERVAL: Duration = Duration::from_secs(5);
/// Reconciliation: with a working watcher, and after it lost events or could not start.
pub const RECONCILE: Duration = Duration::from_secs(300);
pub const RECONCILE_LOST: Duration = Duration::from_secs(60);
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
struct Hints {
    dirty: bool,
    first: Option<Instant>,
    last: Option<Instant>,
    /// The watcher reported an error or dropped events.
    lost: bool,
}

pub struct Watch {
    watcher: Option<RecommendedWatcher>,
    hints: Arc<Mutex<Hints>>,
    ignored: Arc<Mutex<BTreeSet<Vec<u8>>>>,
}

/// Whether `raw` is, or is under, one of `ignored`'s directories.
fn under_ignored(ignored: &BTreeSet<Vec<u8>>, raw: &[u8]) -> bool {
    !ignored.is_empty()
        && (raw
            .iter()
            .enumerate()
            .any(|(i, b)| *b == b'/' && ignored.contains(&raw[..i]))
            || ignored.contains(raw))
}

/// Git control files, in the Git directory or a linked worktree's.
fn control(raw: &[u8]) -> bool {
    let name = raw.rsplit(|b| *b == b'/').next().unwrap_or(raw);
    raw.is_empty()
        || matches!(name, b"HEAD" | b"index" | b"config" | b"packed-refs")
        || raw.starts_with(b"refs/")
        || raw.windows(6).any(|w| w == b"/refs/")
}

fn observe(
    hints: &Mutex<Hints>,
    ignored: &Mutex<BTreeSet<Vec<u8>>>,
    result: notify::Result<Event>,
    root: &Path,
    common: &Path,
) {
    let mut hints = hints.lock().unwrap_or_else(|p| p.into_inner());
    let mut relevant = false;
    match result {
        Err(_) => {
            hints.lost = true;
            relevant = true;
        }
        Ok(event) => {
            if event.need_rescan() {
                hints.lost = true;
                relevant = true;
            }
            if !matches!(event.kind, EventKind::Access(_)) {
                let ignored = ignored.lock().unwrap_or_else(|p| p.into_inner());
                for path in &event.paths {
                    if relevant {
                        break;
                    }
                    if let Ok(relative) = path.strip_prefix(common) {
                        // Objects, logs and locks do not change the map.
                        relevant = control(relative.as_os_str().as_bytes());
                        continue;
                    }
                    let Ok(relative) = path.strip_prefix(root) else {
                        continue;
                    };
                    let raw = relative.as_os_str().as_bytes();
                    relevant = !(raw.is_empty()
                        || raw == b".git"
                        || raw.starts_with(b".git/")
                        || under_ignored(&ignored, raw));
                }
            }
        }
    }
    if relevant {
        let now = Instant::now();
        hints.dirty = true;
        hints.first.get_or_insert(now);
        hints.last = Some(now);
    }
}

impl Watch {
    /// Watches `root` and the Git directory `common`. A watcher that cannot start
    /// leaves the project on the shorter reconciliation interval.
    pub fn start(root: &Path, common: &Path) -> Watch {
        let hints = Arc::new(Mutex::new(Hints::default()));
        let ignored: Arc<Mutex<BTreeSet<Vec<u8>>>> = Arc::new(Mutex::new(BTreeSet::new()));
        let (root_owned, common_owned): (PathBuf, PathBuf) =
            (root.to_path_buf(), common.to_path_buf());
        let (h, k) = (hints.clone(), ignored.clone());
        let watcher = notify::recommended_watcher(move |result| {
            observe(&h, &k, result, &root_owned, &common_owned)
        })
        .ok()
        .and_then(|mut watcher| {
            watcher.watch(root, RecursiveMode::Recursive).ok()?;
            if !common.starts_with(root) {
                watcher.watch(common, RecursiveMode::Recursive).ok()?;
            }
            Some(watcher)
        });
        if watcher.is_none() {
            hints.lock().unwrap_or_else(|p| p.into_inner()).lost = true;
        }
        Watch {
            watcher,
            hints,
            ignored,
        }
    }

    /// Adopts the ignored directories the latest run reported.
    pub fn ignore(&self, directories: Vec<Vec<u8>>) {
        *self.ignored.lock().unwrap_or_else(|p| p.into_inner()) = directories.into_iter().collect();
    }

    /// Whether settled hints are waiting: quiet for [`DEBOUNCE`], or a burst
    /// older than [`SETTLE`].
    pub fn due(&self) -> bool {
        let hints = self.hints.lock().unwrap_or_else(|p| p.into_inner());
        hints.dirty
            && (hints.last.is_some_and(|l| l.elapsed() >= DEBOUNCE)
                || hints.first.is_some_and(|f| f.elapsed() >= SETTLE))
    }

    /// Clears the waiting hints (a run is starting).
    pub fn take(&self) {
        let mut hints = self.hints.lock().unwrap_or_else(|p| p.into_inner());
        hints.dirty = false;
        hints.first = None;
        hints.last = None;
    }

    pub fn reconcile_interval(&self) -> Duration {
        let lost =
            self.watcher.is_none() || self.hints.lock().unwrap_or_else(|p| p.into_inner()).lost;
        if lost {
            interval("ATLAS_ARCHITECTURE_RECONCILE_MS", RECONCILE_LOST)
        } else {
            interval("ATLAS_ARCHITECTURE_RECONCILE_MS", RECONCILE)
        }
    }

    /// Drops the native watcher off the caller's thread: stopping an FSEvents
    /// stream may wait, and the control loop must not.
    pub fn retire(self) {
        let _ = std::thread::Builder::new()
            .name("atlas-architecture-unwatch".into())
            .spawn(move || drop(self));
    }

    #[cfg(test)]
    pub fn hint(&self, root: &Path, common: &Path, path: &Path) {
        let event = Event::new(EventKind::Modify(notify::event::ModifyKind::Any))
            .add_path(path.to_path_buf());
        observe(&self.hints, &self.ignored, Ok(event), root, common);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ignored_directories_and_git_internals_are_not_hints() {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().join("repo");
        let common = root.join(".git");
        std::fs::create_dir_all(&common).unwrap();
        let watch = Watch::start(&root, &common);
        let dirty = |w: &Watch| std::mem::take(&mut w.hints.lock().unwrap().dirty);
        // Git objects and logs are not hints; control files are, also for a worktree.
        watch.hint(&root, &common, &common.join("objects/ab/cdef"));
        watch.hint(&root, &common, &common.join("logs/HEAD.lock"));
        assert!(!dirty(&watch));
        for control in [
            "index",
            "HEAD",
            "refs/heads/main",
            "worktrees/w/HEAD",
            "worktrees/w/index",
        ] {
            watch.hint(&root, &common, &common.join(control));
            assert!(dirty(&watch), "{control}");
        }
        // Before any run reports ignored directories, every path counts.
        watch.hint(&root, &common, &root.join("node_modules/a/b.js"));
        assert!(dirty(&watch));
        watch.ignore(vec![b"node_modules".to_vec(), b"web/dist".to_vec()]);
        for quiet in ["node_modules", "node_modules/a/b.js", "web/dist/x/y.js"] {
            watch.hint(&root, &common, &root.join(quiet));
            assert!(!dirty(&watch), "{quiet}");
        }
        // Siblings and new source directories still count.
        for path in [
            "node_modules_notes.md",
            "web/distribution/a.js",
            "web/src/a.ts",
            "services/new.py",
            "compose.yml",
        ] {
            watch.hint(&root, &common, &root.join(path));
            assert!(dirty(&watch), "{path}");
        }
        // Settling: not due right after a hint, due after the debounce.
        watch.hint(&root, &common, &root.join("README.md"));
        assert!(!watch.due());
        std::thread::sleep(DEBOUNCE + Duration::from_millis(20));
        assert!(watch.due());
        watch.take();
        assert!(!watch.due());
        watch.retire();
    }
}
