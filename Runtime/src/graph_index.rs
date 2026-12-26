//! Reconstructible source-index cache. Never owns sessions, terminals or ISO workspaces.
use crate::watch_events::{self, Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use crate::{
    code_map, graph,
    graph_cache::{Storage, CACHE_BYTES},
    protocol,
};
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    io::Write,
    os::unix::{ffi::OsStrExt, fs::MetadataExt},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc, Mutex, OnceLock, TryLockError,
    },
    time::{Duration, Instant},
};
const PROJECTS: usize = 8;
const GENERATIONS: usize = 2;
const DIRTY_PATHS: usize = 2_048;
const RECONCILE: Duration = Duration::from_secs(60);
const DEBOUNCE: Duration = Duration::from_millis(150);
#[derive(Clone, Serialize, Deserialize, PartialEq, Eq)]
struct RepositoryIdentity {
    root: PathBuf,
    common: PathBuf,
    root_inode: (u64, u64),
    common_inode: (u64, u64),
}
impl RepositoryIdentity {
    fn read(root: &Path, common: &Path, deadline: Instant) -> Result<Self> {
        // Validate registered Git identity even when serving an old cached page.
        let git = code_map::repository_until(root, common, deadline)?;
        let root_meta = std::fs::metadata(&git.root)?;
        let common = common.canonicalize()?;
        let common_meta = std::fs::metadata(&common)?;
        Ok(Self {
            root: git.root,
            common,
            root_inode: (root_meta.dev(), root_meta.ino()),
            common_inode: (common_meta.dev(), common_meta.ino()),
        })
    }
}
#[derive(Default)]
struct Hints {
    paths: BTreeSet<Vec<u8>>,
    rescan: bool,
    first: Option<Instant>,
    last: Option<Instant>,
    errors: usize,
}
impl Hints {
    fn observe(&mut self, result: watch_events::Result<Event>, root: &Path, common: &Path) {
        let event = match result {
            Ok(event) => event,
            Err(_) => {
                self.errors = self.errors.saturating_add(1);
                self.rescan = true;
                return;
            }
        };
        if event.need_rescan() {
            self.rescan = true;
        }
        if matches!(event.kind, EventKind::Access(_)) {
            return;
        }
        for path in event.paths {
            if let Ok(relative) = path.strip_prefix(common) {
                let raw = relative.as_os_str().as_bytes();
                // Object/log/lock writes do not affect graph meaning. HEAD/refs/index/config do.
                if raw.is_empty()
                    || raw == b"HEAD"
                    || raw == b"index"
                    || raw == b"config"
                    || raw == b"packed-refs"
                    || raw.starts_with(b"refs/")
                {
                    self.rescan = true;
                }
                continue;
            }
            if let Ok(relative) = path.strip_prefix(root) {
                let raw = relative.as_os_str().as_bytes();
                if raw == b".git" || raw.starts_with(b".git/") {
                    self.rescan = true;
                    continue;
                }
                if raw.len() > 16 * 1024 || self.paths.len() >= DIRTY_PATHS {
                    self.paths.clear();
                    self.rescan = true;
                } else if !raw.is_empty() {
                    self.paths.insert(raw.to_vec());
                }
            }
        }
        if self.rescan || !self.paths.is_empty() {
            let now = Instant::now();
            self.first.get_or_insert(now);
            self.last = Some(now);
        }
    }
    fn take(&mut self) -> Self {
        let errors = self.errors;
        let mut value = std::mem::take(self);
        self.errors = errors;
        value.errors = errors;
        value
    }
    fn settling(&self) -> bool {
        !self.rescan
            && self.last.is_some_and(|last| last.elapsed() < DEBOUNCE)
            && self
                .first
                .is_some_and(|first| first.elapsed() < Duration::from_secs(1))
    }
}
#[derive(Clone)]
struct State {
    files: Arc<BTreeMap<String, graph::CachedFile>>,
    generations: VecDeque<Arc<graph::Inventory>>,
    head: String,
    index: Arc<Vec<u8>>,
    last_full: Instant,
    stats: graph::ScanStats,
    recovered: bool,
    error: Option<String>,
    persistence_error: Option<String>,
    recovery_notice: Option<String>,
    needs_save: bool,
}
impl Default for State {
    fn default() -> Self {
        Self {
            files: Arc::new(BTreeMap::new()),
            generations: VecDeque::new(),
            head: String::new(),
            index: Arc::new(vec![]),
            last_full: Instant::now(),
            stats: Default::default(),
            recovered: false,
            error: None,
            persistence_error: None,
            recovery_notice: None,
            needs_save: false,
        }
    }
}
#[derive(Serialize, Deserialize)]
struct DiskCache {
    format: u32,
    settings: String,
    project_id: String,
    identity: RepositoryIdentity,
    files: BTreeMap<String, graph::CachedFile>,
    head: String,
    index: Vec<u8>,
    generations: Vec<graph::Inventory>,
}
struct Project {
    identity: RepositoryIdentity,
    state: Mutex<State>,
    refresh: Mutex<()>,
    initialized: OnceLock<()>,
    hints: Arc<Mutex<Hints>>,
    watcher: OnceLock<Option<RecommendedWatcher>>,
    removed: AtomicBool,
    storage: Arc<Storage>,
}
struct Retired {
    id: String,
    project: Option<Arc<Project>>,
}
pub struct GraphIndex {
    storage: Arc<Storage>,
    projects: Mutex<VecDeque<(String, Arc<Project>)>>,
    cleanup: mpsc::SyncSender<Retired>,
}
impl GraphIndex {
    pub fn new(data: &Path) -> Self {
        let storage = Arc::new(Storage::new(data));
        let (cleanup, pending) = mpsc::sync_channel::<Retired>(PROJECTS);
        let disk = storage.clone();
        // One bounded maintenance worker: project removal never spawns unbounded threads
        // or destroys a native watcher on the terminal/control loop.
        std::thread::spawn(move || {
            while let Ok(retired) = pending.recv() {
                if let Some(project) = retired.project.as_ref() {
                    let _guard = project.refresh.lock().unwrap_or_else(|p| p.into_inner());
                    disk.remove(&retired.id);
                } else {
                    disk.remove(&retired.id);
                }
                drop(retired);
            }
        });
        Self {
            storage,
            projects: Mutex::new(VecDeque::new()),
            cleanup,
        }
    }
    pub fn remove(&self, id: &str) {
        let mut projects = self.projects.lock().unwrap_or_else(|p| p.into_inner());
        let project = projects
            .iter()
            .position(|(key, _)| key == id)
            .and_then(|i| projects.remove(i))
            .map(|(_, p)| p);
        if let Some(project) = &project {
            project.removed.store(true, Ordering::Release);
        }
        if let Err(error) = self.cleanup.try_send(Retired {
            id: id.to_owned(),
            project,
        }) {
            // Saturation keeps at most the already-resident tombstones. Eviction on an
            // inspection worker releases them; orphan disk files remain under the disk cap.
            let retired = match error {
                mpsc::TrySendError::Full(value) | mpsc::TrySendError::Disconnected(value) => value,
            };
            if let Some(project) = retired.project {
                projects.push_back((retired.id, project));
            }
        }
    }
    fn project(
        &self,
        id: &str,
        root: &Path,
        common: &Path,
        deadline: Instant,
    ) -> Result<Arc<Project>> {
        let identity = RepositoryIdentity::read(root, common, deadline)?;
        let mut projects = self
            .projects
            .lock()
            .map_err(|_| anyhow::anyhow!("Graph cache unavailable"))?;
        if let Some(position) = projects.iter().position(|(key, _)| key == id) {
            // Keep the original identity on rejection; repeated requests must also fail closed.
            if projects[position].1.identity != identity {
                bail!("Project repository identity changed; indexing refused");
            }
            if projects[position].1.removed.load(Ordering::Acquire) {
                bail!("Project was removed; indexing refused");
            }
            let entry = projects.remove(position).unwrap();
            let project = entry.1.clone();
            projects.push_back(entry);
            return Ok(project);
        }
        let retired = if projects.len() >= PROJECTS {
            let position = projects
                .iter()
                .position(|(_, p)| Arc::strong_count(p) == 1)
                .context("Graph cache is busy; refresh shortly")?;
            projects.remove(position)
        } else {
            None
        };
        // Creation is cheap. Watcher setup and disk loading happen after releasing this lock.
        let project = Arc::new(Project::new(identity, self.storage.clone()));
        projects.push_back((id.to_owned(), project.clone()));
        drop(projects);
        drop(retired);
        Ok(project)
    }
    #[cfg(test)]
    pub fn inspect(&self, request: graph::Request, root: &Path, common: &Path) -> Result<Value> {
        self.inspect_configured(
            request,
            root,
            common,
            &crate::graph_config::Configuration::empty(),
        )
    }
    pub fn inspect_configured(
        &self,
        request: graph::Request,
        root: &Path,
        common: &Path,
        configuration: &crate::graph_config::Configuration,
    ) -> Result<Value> {
        let deadline = Instant::now() + Duration::from_secs(15);
        request.validate()?;
        let version = request.schema_version()?;
        let project = self.project(request.project_id(), root, common, deadline)?;
        project.initialize(request.project_id(), deadline)?;
        let mut state = project.snapshot()?;
        if version == 2 {
            if let Some(revision) = request.revision() {
                let inventory = state
                    .generations
                    .iter()
                    .find(|g| g.revision == revision)
                    .context(
                    "Graph generation expired or unavailable; refresh the overview before paging",
                )?;
                return graph::page(request, inventory);
            }
        }
        if version == 1 && request.revision().is_some() && !state.generations.is_empty() {
            let (git, paths) = code_map::inventory_until(
                &project.identity.root,
                &project.identity.common,
                deadline,
            )?;
            let stamps = graph::stamps(&git.root, &paths, deadline)?;
            let lost = project
                .hints
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .rescan;
            if state.generations.back().is_some_and(|g| {
                g.overview["configuration_revision"].as_str() != Some(&configuration.revision)
                    || g.overview["grouping_settings"].as_str()
                        != Some(crate::graph_config::SETTINGS)
                    || g.overview["analysis_settings"].as_str()
                        != Some(graph::analysis_settings().as_str())
                    || !crate::graph_coverage::compatible(&g.overview["scope_coverage"])
            }) || lost
                || state.head != git.text(&["rev-parse", "HEAD"])?
                || state.index.as_ref() != &git.bytes(&["ls-files", "--stage", "-z"])?
                || state.files.len() != stamps.len()
                || stamps
                    .iter()
                    .any(|(path, stamp)| state.files.get(path).is_none_or(|f| f.stamp != *stamp))
            {
                bail!("Stale graph revision; refresh the overview before paging");
            }
            return graph::page(request, state.generations.back().unwrap());
        }
        let mut pending = version == 2
            && !request.refresh()
            && state.generations.back().is_some_and(|g| {
                g.overview["configuration_revision"].as_str() == Some(&configuration.revision)
                    && g.overview["grouping_settings"].as_str()
                        == Some(crate::graph_config::SETTINGS)
                    && g.overview["analysis_settings"].as_str()
                        == Some(graph::analysis_settings().as_str())
                    && crate::graph_coverage::compatible(&g.overview["scope_coverage"])
            })
            && project
                .hints
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .settling();
        if !pending {
            match project.refresh.try_lock() {
                Ok(_guard) => {
                    state = project.snapshot()?;
                    let previous = state.clone();
                    let result = project.update(
                        request.project_id(),
                        &mut state,
                        request.refresh(),
                        deadline,
                        configuration,
                    );
                    if let Err(error) = &result {
                        state = previous;
                        state.error = Some(format!("{error:#}"));
                    }
                    project.check_active()?;
                    // Publication is a short pointer swap. Content reads, parsing, checksumming,
                    // and disk writes never hold the mutex used by cached detail requests.
                    *project
                        .state
                        .lock()
                        .map_err(|_| anyhow::anyhow!("Graph cache unavailable"))? = state.clone();
                    if version == 1 || state.generations.is_empty() {
                        result?;
                    }
                }
                Err(TryLockError::WouldBlock) => {
                    if version == 1 || state.generations.is_empty() {
                        bail!("Graph refresh already in progress; refresh shortly");
                    }
                    pending = true;
                }
                Err(TryLockError::Poisoned(_)) => bail!("Graph refresh unavailable"),
            }
        }
        let inventory = state
            .generations
            .back()
            .context("Graph has no published generation")?;
        let mut value = graph::page(request, inventory)?;
        if version == 1 && value.get("observed_at").is_some() {
            value["observed_at"] = json!(protocol::now());
        }
        if version == 2 {
            value["schema_version"] = json!(2);
            value["generation"] = json!(inventory.revision);

            value["index_state"] = json!({"state":if state.error.is_some() {"stale"} else if pending {"refresh_pending"} else {"ready"},"error":state.error,"cache_error":state.persistence_error.as_ref().or(state.recovery_notice.as_ref()),"watching":project.watcher.get().is_some_and(Option::is_some),"watcher_errors":project.hints.lock().unwrap_or_else(|p|p.into_inner()).errors,"recovered_from_disk":state.recovered,"retained_generations":state.generations.len(),"last_scan":state.stats});
            return graph::bounded(value, graph::OVERVIEW_BYTES);
        }
        Ok(value)
    }
}
impl Project {
    fn new(identity: RepositoryIdentity, storage: Arc<Storage>) -> Self {
        Self {
            identity,
            storage,
            state: Mutex::new(State::default()),
            refresh: Mutex::new(()),
            initialized: OnceLock::new(),
            hints: Arc::new(Mutex::new(Hints::default())),
            watcher: OnceLock::new(),
            removed: AtomicBool::new(false),
        }
    }
    fn check_active(&self) -> Result<()> {
        if self.removed.load(Ordering::Acquire) {
            bail!("Project was removed; indexing refused");
        }
        Ok(())
    }
    fn snapshot(&self) -> Result<State> {
        self.check_active()?;
        Ok(self
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("Graph cache unavailable"))?
            .clone())
    }
    fn initialize(&self, id: &str, deadline: Instant) -> Result<()> {
        if self.initialized.get().is_some() {
            return Ok(());
        }
        let _guard = self
            .refresh
            .lock()
            .map_err(|_| anyhow::anyhow!("Graph cache unavailable"))?;
        self.check_active()?;
        if self.initialized.get().is_some() {
            return Ok(());
        }
        let events = self.hints.clone();
        let root = self.identity.root.clone();
        let common = self.identity.common.clone();
        let watcher = RecommendedWatcher::new(
            move |event| {
                events
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .observe(event, &root, &common);
            },
            watch_events::Config::default().with_follow_symlinks(false),
        )
        .and_then(|mut watcher| {
            watcher.watch(&self.identity.root, RecursiveMode::Recursive)?;
            if !self.identity.common.starts_with(&self.identity.root) {
                watcher.watch(&self.identity.common, RecursiveMode::Recursive)?;
            }
            Ok(watcher)
        });
        if watcher.is_err() {
            let mut hints = self.hints.lock().unwrap_or_else(|p| p.into_inner());
            hints.rescan = true;
            hints.errors = 1;
        }
        let mut state = State::default();
        match self.load(id, deadline) {
            Ok(Some(disk)) => {
                state.head = disk.head;
                state.index = Arc::new(disk.index);
                state.files = Arc::new(disk.files);
                state.generations = disk.generations.into_iter().map(Arc::new).collect();
                state.recovered = true;
            }
            Ok(None) => {}
            Err(error) => {
                state.recovery_notice = Some(format!("Index cache rebuilt: {error:#}"));
            }
        }
        self.check_active()?;
        *self
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("Graph cache unavailable"))? = state;
        let _ = self.watcher.set(watcher.ok());
        let _ = self.initialized.set(());
        Ok(())
    }
    fn load(&self, id: &str, deadline: Instant) -> Result<Option<DiskCache>> {
        let Some(mut disk): Option<DiskCache> = self.storage.load(id, deadline)? else {
            return Ok(None);
        };
        let settings = graph::analysis_settings();
        let previous_without_rust = settings
            .strip_suffix(&format!(";{}", crate::rust_index::SETTINGS))
            .expect("Rust settings suffix");
        let upgrade_rust = disk.settings == previous_without_rust;
        let upgrade_rust_review = disk.settings
            == settings.replace(
                crate::rust_index::SETTINGS,
                crate::rust_index::PREVIOUS_SETTINGS,
            );
        let previous_without_go = previous_without_rust
            .strip_suffix(&format!(";{}", crate::go_index::SETTINGS))
            .expect("Go settings suffix");
        let upgrade_go = disk.settings == previous_without_go;
        let upgrade_go_review = disk.settings
            == previous_without_rust.replace(
                crate::go_index::SETTINGS,
                crate::go_index::PREVIOUS_SETTINGS,
            );
        let upgrade_commonjs = [
            crate::js_index::PREVIOUS_SETTINGS,
            crate::js_index::PREVIOUS_COMMONJS_SETTINGS,
        ]
        .iter()
        .any(|previous| {
            disk.settings == previous_without_rust.replace(crate::js_index::SETTINGS, previous)
                || disk.settings == previous_without_go.replace(crate::js_index::SETTINGS, previous)
        });
        if disk.format != 2
            || disk.project_id != id
            || (disk.settings != settings
                && !upgrade_commonjs
                && !upgrade_go
                && !upgrade_go_review
                && !upgrade_rust
                && !upgrade_rust_review)
            || disk.identity != self.identity
            || disk.generations.is_empty()
            || disk.generations.len() > GENERATIONS
            || disk.files.len() > 50_000
            || disk
                .generations
                .iter()
                .any(|g| g.overview["project_id"] != id || g.overview["revision"] != g.revision)
        {
            bail!("incompatible index cache identity/settings");
        }
        if upgrade_commonjs {
            for file in disk.files.values_mut() {
                file.upgrade_commonjs_extraction();
            }
        }
        if upgrade_go_review {
            for file in disk.files.values_mut() {
                file.upgrade_go_extraction();
            }
        }
        if upgrade_rust_review {
            for file in disk.files.values_mut() {
                file.upgrade_rust_extraction();
            }
        }
        Ok(Some(disk))
    }
    fn update(
        &self,
        id: &str,
        state: &mut State,
        explicit: bool,
        deadline: Instant,
        configuration: &crate::graph_config::Configuration,
    ) -> Result<()> {
        // A control-loop edit can overtake an already admitted overview. Never let an
        // older captured configuration replace a newer published generation.
        if state
            .generations
            .back()
            .and_then(|g| g.overview["configuration_revision"].as_str())
            .and_then(|r| r.parse::<i64>().ok())
            .is_some_and(|r| r > configuration.revision.parse::<i64>().unwrap_or(0))
        {
            return Ok(());
        }
        let hints = self.hints.lock().unwrap_or_else(|p| p.into_inner()).take();
        let result = (|| {
            let (git, paths) =
                code_map::inventory_until(&self.identity.root, &self.identity.common, deadline)?;
            let head = git.text(&["rev-parse", "HEAD"])?;
            let index = git.bytes(&["ls-files", "--stage", "-z"])?;
            let stamps = graph::stamps(&git.root, &paths, deadline)?;
            let force = explicit || hints.rescan || state.last_full.elapsed() >= RECONCILE;
            let changed = state.generations.back().is_none_or(|g| {
                g.overview["configuration_revision"].as_str() != Some(&configuration.revision)
                    || g.overview["grouping_settings"].as_str()
                        != Some(crate::graph_config::SETTINGS)
                    || g.overview["analysis_settings"].as_str()
                        != Some(graph::analysis_settings().as_str())
                    || !crate::graph_coverage::compatible(&g.overview["scope_coverage"])
            }) || state.head != head
                || state.index.as_ref() != &index
                || state.files.len() != stamps.len()
                || stamps
                    .iter()
                    .any(|(path, stamp)| state.files.get(path).is_none_or(|f| f.stamp != *stamp));
            if force || changed || !hints.paths.is_empty() {
                let scanned = graph::scan_configured(
                    id,
                    &git.root,
                    &self.identity.common,
                    &state.files,
                    graph::ScanOptions {
                        force,
                        dirty: &hints.paths,
                        deadline,
                    },
                    configuration,
                    || {},
                )?;
                let fresh_size = encoded_size(&scanned.inventory, deadline)?;
                let cache_size = encoded_size(&scanned.cache, deadline)?;
                if fresh_size + cache_size + scanned.index.len() * 4 + 8192 > CACHE_BYTES {
                    bail!("Graph limit reached: retained index exceeds 64 MiB");
                }
                let mut generations = state.generations.clone();
                // Revisited content reuses its retained immutable publication (including observed_at).
                let next = if let Some(position) = generations
                    .iter()
                    .position(|g| g.revision == scanned.inventory.revision)
                {
                    generations.remove(position).unwrap()
                } else {
                    Arc::new(scanned.inventory)
                };
                generations.push_back(next);
                while generations.len() > GENERATIONS {
                    generations.pop_front();
                }
                if generations.len() > 1
                    && fresh_size
                        + cache_size
                        + encoded_size(generations.front().unwrap().as_ref(), deadline)?
                        + scanned.index.len() * 4
                        + 8192
                        > CACHE_BYTES
                {
                    generations.pop_front();
                }
                self.check_active()?;
                state.generations = generations;
                state.files = Arc::new(scanned.cache);
                state.stats = scanned.stats;
                state.head = scanned.head;
                state.index = Arc::new(scanned.index);
                state.needs_save = true;
                if force {
                    state.last_full = Instant::now();
                }
            }
            if RepositoryIdentity::read(&self.identity.root, &self.identity.common, deadline)?
                != self.identity
            {
                bail!("Project repository identity changed while indexing; publication refused");
            }
            state.error = None;
            if state.needs_save {
                self.check_active()?;
                match self.persist(id, state, deadline) {
                    Ok(()) => {
                        state.persistence_error = None;
                        state.needs_save = false;
                    }
                    Err(error) => {
                        state.persistence_error = Some(format!("Index cache not saved: {error:#}"));
                    }
                }
            }
            Ok(())
        })();
        if result.is_err() {
            self.hints.lock().unwrap_or_else(|p| p.into_inner()).rescan = true;
        }
        result
    }
    fn persist(&self, id: &str, state: &State, deadline: Instant) -> Result<()> {
        #[derive(Serialize)]
        struct Borrowed<'a> {
            format: u32,
            settings: &'a str,
            project_id: &'a str,
            identity: &'a RepositoryIdentity,
            files: &'a BTreeMap<String, graph::CachedFile>,
            head: &'a str,
            index: &'a [u8],
            generations: Vec<&'a graph::Inventory>,
        }
        self.storage.save(
            id,
            &Borrowed {
                format: 2,
                settings: &graph::analysis_settings(),
                project_id: id,
                identity: &self.identity,
                files: &state.files,
                head: &state.head,
                index: &state.index,
                generations: state.generations.iter().map(Arc::as_ref).collect(),
            },
            PROJECTS,
            deadline,
        )
    }
}
fn encoded_size(value: &impl Serialize, deadline: Instant) -> Result<usize> {
    struct Counter {
        bytes: usize,
        deadline: Instant,
    }
    impl Write for Counter {
        fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
            if Instant::now() >= self.deadline {
                return Err(std::io::Error::other("Graph index deadline exceeded"));
            }
            self.bytes = self.bytes.saturating_add(bytes.len());
            if self.bytes > CACHE_BYTES {
                return Err(std::io::Error::other(
                    "Graph limit reached: retained index exceeds 64 MiB",
                ));
            }
            Ok(bytes.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    let mut count = Counter { bytes: 0, deadline };
    serde_json::to_writer(&mut count, value)?;
    Ok(count.bytes)
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::watch_events::{event::Flag, Error as WatchError};

    #[test]
    fn watcher_hints_coalesce_bound_memory_and_promote_loss_to_reconciliation() {
        let root = Path::new("/fixture");
        let common = root.join(".git");
        let mut hints = Hints::default();
        for _ in 0..10 {
            hints.observe(
                Ok(Event::new(EventKind::Any).add_path(root.join("a.js"))),
                root,
                &common,
            );
        }
        assert_eq!(hints.paths.len(), 1);
        assert!(hints.settling());
        hints.last = Some(Instant::now() - DEBOUNCE);
        assert!(!hints.settling());
        for n in 0..DIRTY_PATHS + 10 {
            hints.observe(
                Ok(Event::new(EventKind::Any).add_path(root.join(format!("{n}.js")))),
                root,
                &common,
            );
        }
        assert!(hints.rescan);
        assert!(hints.paths.len() <= DIRTY_PATHS);
        let batch = hints.take();
        assert!(batch.rescan);
        assert!(hints.paths.is_empty());
        hints.observe(
            Ok(Event::new(EventKind::Any).set_flag(Flag::Rescan)),
            root,
            &common,
        );
        assert!(hints.rescan);
        hints.take();
        hints.observe(Err(WatchError::generic("watcher lost")), root, &common);
        assert!(hints.rescan);
        assert_eq!(hints.errors, 1);
    }

    fn fixture() -> tempfile::TempDir {
        let directory = tempfile::tempdir().unwrap();
        for args in [
            vec!["init", "-q", "-b", "main"],
            vec!["config", "user.email", "fixture@example.invalid"],
            vec!["config", "user.name", "Fixture"],
        ] {
            assert!(std::process::Command::new(crate::platform::git())
                .arg("-C")
                .arg(directory.path())
                .args(args)
                .status()
                .unwrap()
                .success());
        }
        std::fs::write(directory.path().join("main.js"), "import './target.js';").unwrap();
        std::fs::write(directory.path().join("target.js"), "export default 1;").unwrap();
        for args in [vec!["add", "."], vec!["commit", "-qm", "fixture"]] {
            assert!(std::process::Command::new(crate::platform::git())
                .arg("-C")
                .arg(directory.path())
                .args(args)
                .status()
                .unwrap()
                .success());
        }
        directory
    }
    fn overview(index: &GraphIndex, root: &Path) -> Value {
        index
            .inspect(
                graph::Request::parse("project.graph", json!({"id":"fixture","schema_version":2}))
                    .unwrap(),
                root,
                &root.join(".git"),
            )
            .unwrap()
    }

    #[test]
    fn watcher_loss_and_periodic_reconciliation_force_content_reads_without_metadata_changes() {
        let root = fixture();
        let data = tempfile::tempdir().unwrap();
        let index = GraphIndex::new(data.path());
        let first = overview(&index, root.path());
        let project = index
            .project(
                "fixture",
                root.path(),
                &root.path().join(".git"),
                Instant::now() + Duration::from_secs(15),
            )
            .unwrap();
        project.hints.lock().unwrap().observe(
            Err(WatchError::generic("lost")),
            root.path(),
            &root.path().join(".git"),
        );
        // Error recovery is immediate, not held indefinitely by event debounce.
        let recovered = overview(&index, root.path());
        assert_eq!(recovered["revision"], first["revision"]);
        assert_eq!(recovered["index_state"]["last_scan"]["read_files"], 2);
        project.state.lock().unwrap().last_full = Instant::now() - RECONCILE;
        let reconciled = overview(&index, root.path());
        assert_eq!(reconciled["index_state"]["last_scan"]["read_files"], 2);
        assert_eq!(reconciled["index_state"]["last_scan"]["reused_files"], 0);
    }

    #[test]
    fn concurrent_refreshes_share_a_published_generation_and_atomic_cache() {
        let root = fixture();
        let data = tempfile::tempdir().unwrap();
        let index = Arc::new(GraphIndex::new(data.path()));
        let mut threads = vec![];
        for _ in 0..2 {
            let index = index.clone();
            let path = root.path().to_owned();
            threads.push(std::thread::spawn(move || {
                index.inspect(
                    graph::Request::parse(
                        "project.graph",
                        json!({"id":"fixture","schema_version":2}),
                    )
                    .unwrap(),
                    &path,
                    &path.join(".git"),
                )
            }));
        }
        let a = threads.remove(0).join().unwrap();
        let b = threads.remove(0).join().unwrap();
        let successful: Vec<_> = [&a, &b]
            .into_iter()
            .filter_map(|r| r.as_ref().ok())
            .collect();
        assert!(!successful.is_empty());
        for response in &successful {
            assert_eq!(response["revision"], successful[0]["revision"]);
        }
        for error in [&a, &b].into_iter().filter_map(|r| r.as_ref().err()) {
            assert!(error.to_string().contains("refresh already in progress"));
        }
        let project = index
            .project(
                "fixture",
                root.path(),
                &root.path().join(".git"),
                Instant::now() + Duration::from_secs(15),
            )
            .unwrap();
        let cache = project
            .load("fixture", Instant::now() + Duration::from_secs(15))
            .unwrap()
            .unwrap();
        assert_eq!(cache.generations.len(), 1);
        assert_eq!(cache.files.len(), 2);
    }

    #[test]
    fn git_object_events_do_not_invalidate_topology_but_head_and_index_do() {
        let root = Path::new("/fixture");
        let common = root.join(".git");
        let mut hints = Hints::default();
        hints.observe(
            Ok(Event::new(EventKind::Any).add_path(common.join("objects/aa/object"))),
            root,
            &common,
        );
        assert!(!hints.rescan);
        hints.observe(
            Ok(Event::new(EventKind::Any).add_path(common.join("HEAD"))),
            root,
            &common,
        );
        assert!(hints.rescan);
        hints.take();
        hints.observe(
            Ok(Event::new(EventKind::Any).add_path(common.join("index"))),
            root,
            &common,
        );
        assert!(hints.rescan);
    }
    #[test]
    fn cached_pages_and_coalesced_overviews_do_not_wait_for_an_active_refresh() {
        let root = fixture();
        let data = tempfile::tempdir().unwrap();
        let index = GraphIndex::new(data.path());
        let initial = overview(&index, root.path());
        let project = index
            .project(
                "fixture",
                root.path(),
                &root.path().join(".git"),
                Instant::now() + Duration::from_secs(15),
            )
            .unwrap();
        let _in_progress = project.refresh.lock().unwrap();
        let start = Instant::now();
        let page=index.inspect(graph::Request::parse("project.graph.files",json!({"id":"fixture","schema_version":2,"revision":initial["revision"],"area_id":initial["areas"][0]["id"]})).unwrap(),root.path(),&root.path().join(".git")).unwrap();
        assert_eq!(page["total_count"], 2);
        // Held for the whole test: waiting for the refresh would never end.
        assert!(start.elapsed() < Duration::from_secs(10));
        let pending = overview(&index, root.path());
        assert_eq!(pending["index_state"]["state"], "refresh_pending");
        assert_eq!(pending["revision"], initial["revision"]);
    }
    #[test]
    fn removal_stays_responsive_when_refresh_and_cleanup_are_busy() {
        let root = fixture();
        let data = tempfile::tempdir().unwrap();
        let index = GraphIndex::new(data.path());
        overview(&index, root.path());
        let project = index
            .project(
                "fixture",
                root.path(),
                &root.path().join(".git"),
                Instant::now() + Duration::from_secs(15),
            )
            .unwrap();
        let guard = project.refresh.lock().unwrap();
        let start = Instant::now();
        index.remove("fixture");
        for n in 0..100 {
            index.remove(&format!("absent-{n}"));
        }
        assert!(start.elapsed() < Duration::from_millis(100));
        assert!(project.check_active().is_err());
        drop(guard);
        let deadline = Instant::now() + Duration::from_secs(2);
        loop {
            let cache: Option<serde_json::Value> = index.storage.load("fixture", deadline).unwrap();
            if cache.is_none() {
                break;
            }
            assert!(Instant::now() < deadline);
            std::thread::sleep(Duration::from_millis(10));
        }
    }
    #[test]
    fn retained_publication_is_immutable_when_source_content_returns() {
        let root = fixture();
        let data = tempfile::tempdir().unwrap();
        let index = GraphIndex::new(data.path());
        let first = overview(&index, root.path());
        std::fs::write(root.path().join("target.js"), "export default 2;").unwrap();
        let request = || {
            graph::Request::parse(
                "project.graph",
                json!({"id":"fixture","schema_version":2,"refresh":true}),
            )
            .unwrap()
        };
        let second = index
            .inspect(request(), root.path(), &root.path().join(".git"))
            .unwrap();
        assert_ne!(second["revision"], first["revision"]);
        std::fs::write(root.path().join("target.js"), "export default 1;").unwrap();
        let returned = index
            .inspect(request(), root.path(), &root.path().join(".git"))
            .unwrap();
        assert_eq!(returned["revision"], first["revision"]);
        assert_eq!(returned["observed_at"], first["observed_at"]);
    }
    #[test]
    fn older_configuration_capture_cannot_replace_newer_published_grouping() {
        let root = fixture();
        let data = tempfile::tempdir().unwrap();
        let index = GraphIndex::new(data.path());
        let configuration = crate::graph_config::Configuration {
            revision: "2".into(),
            ..crate::graph_config::Configuration::empty()
        };
        let request = || {
            graph::Request::parse("project.graph", json!({"id":"fixture","schema_version":2}))
                .unwrap()
        };
        let current = index
            .inspect_configured(
                request(),
                root.path(),
                &root.path().join(".git"),
                &configuration,
            )
            .unwrap();
        let overtaken = index
            .inspect_configured(
                request(),
                root.path(),
                &root.path().join(".git"),
                &crate::graph_config::Configuration::empty(),
            )
            .unwrap();
        assert_eq!(current["revision"], overtaken["revision"]);
        assert_eq!(overtaken["configuration_revision"], "2");
        assert_eq!(overtaken["index_state"]["state"], "ready");
    }

    #[test]
    fn v2_overview_budget_includes_runtime_annotations() {
        let root = fixture();
        let data = tempfile::tempdir().unwrap();
        let index = GraphIndex::new(data.path());
        overview(&index, root.path());
        let project = index
            .project(
                "fixture",
                root.path(),
                &root.path().join(".git"),
                Instant::now() + Duration::from_secs(15),
            )
            .unwrap();
        project.state.lock().unwrap().recovery_notice = Some("x".repeat(graph::OVERVIEW_BYTES));
        let error = index
            .inspect(
                graph::Request::parse("project.graph", json!({"id":"fixture","schema_version":2}))
                    .unwrap(),
                root.path(),
                &root.path().join(".git"),
            )
            .unwrap_err();
        assert!(error.to_string().contains("response byte budget"));
    }
}
