//! Advisory Git metadata from the exact live ISO worktree. Never interprets
//! terminal text, changes Git settings, or supplies provider/lifecycle state.
use anyhow::{bail, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    fs::{self, OpenOptions},
    io::Read,
    os::fd::AsRawFd,
    os::unix::{
        fs::{MetadataExt, OpenOptionsExt},
        net::UnixDatagram,
    },
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc,
    },
    thread::JoinHandle,
    time::{Duration, Instant},
};

const FILE_LIMIT: usize = 1024;
const TRACKING_LIMIT: usize = 256;
const PACKET_LIMIT: usize = 8192;
// Git disables its destination after a datagram write error. The macOS default
// 4 KiB receive buffer can lose a normal command's completion during a short
// receiver scheduling pause. Reserve a bounded burst allowance per observer.
const TRACE_RECEIVE_BUFFER: libc::c_int = 64 * 1024;
const COMPLETED_LIMIT: usize = 4096;
// The final self-observation proves Git used this exact ordered environment list.
// Earlier repository-redirection fields veto attribution; their values are never kept.
pub const TRACE_ENV_VARS: &str = "GIT_DIR,GIT_COMMON_DIR,GIT_WORK_TREE,GIT_INDEX_FILE,GIT_OBJECT_DIRECTORY,GIT_ALTERNATE_OBJECT_DIRECTORIES,GIT_TRACE2_ENV_VARS";
pub const COMMANDS: &[&str] = &[
    "add",
    "commit",
    "status",
    "diff",
    "checkout",
    "switch",
    "restore",
    "reset",
    "rm",
    "mv",
    "merge",
    "rebase",
    "cherry-pick",
    "revert",
    "stash",
    "fetch",
    "pull",
    "push",
    "branch",
    "log",
    "show",
];

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Metadata {
    pub source: String,
    pub kind: String,
    pub value: String,
    pub file_id: Option<String>,
}
fn metadata(source: &str, kind: &str, value: &str, file_id: Option<String>) -> Metadata {
    Metadata {
        source: source.into(),
        kind: kind.into(),
        value: value.into(),
        file_id,
    }
}
pub fn valid(source: &str, kind: &str, value: &str) -> bool {
    match (source, kind) {
        ("git_status", "file_state") => {
            ["clean", "??", "D.+??"].contains(&value) || valid_xy(value.as_bytes())
        }
        ("git_trace2", "git_operation") => value.split_once(':').is_some_and(|(command, state)| {
            COMMANDS.contains(&command) && ["started", "finished", "failed"].contains(&state)
        }),
        ("git_status", "observer_state") => ["available", "unavailable"].contains(&value),
        ("git_trace2", "observer_state") => {
            ["enabled", "preserved_target", "unavailable"].contains(&value)
        }
        ("git_status" | "git_trace2", "observer_gap") => {
            ["tracking_limit", "queue_pressure", "packet_limit"].contains(&value)
        }
        _ => false,
    }
}
fn valid_xy(xy: &[u8]) -> bool {
    xy.len() == 2 && xy != b".." && xy.iter().all(|b| b".MADTU".contains(b))
}

#[derive(Clone)]
struct Binding {
    root: PathBuf,
    common: PathBuf,
    identities: [(u64, u64); 3],
    git_pointer: Vec<u8>,
    git_dir: PathBuf,
    common_pointer: Vec<u8>,
    git_dir_identity: (u64, u64),
}
fn pointer(path: &Path) -> Result<Vec<u8>> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)?;
    if !file.metadata()?.is_file() {
        bail!("Nonregular Git worktree pointer");
    }
    let mut bytes = Vec::new();
    file.take(4097).read_to_end(&mut bytes)?;
    if bytes.len() > 4096 {
        bail!("Oversized worktree pointer");
    }
    Ok(bytes)
}
fn identity(path: &Path) -> Result<(u64, u64)> {
    let m = fs::symlink_metadata(path)?;
    if m.file_type().is_symlink() {
        bail!("Symlinked Git observation root");
    }
    Ok((m.dev(), m.ino()))
}
impl Binding {
    fn new(root: &Path, common: &Path) -> Result<Self> {
        let canonical = root.canonicalize()?;
        if canonical != root || common.canonicalize()? != common {
            bail!("Noncanonical Git observation root");
        }
        let identities = [
            identity(root)?,
            identity(&root.join(".git"))?,
            identity(common)?,
        ];
        // ISO uses a regular .git pointer, never a nested repository directory.
        let git_pointer = pointer(&root.join(".git"))?;
        let git = crate::review::GitReader::for_observation(
            root,
            Instant::now() + Duration::from_secs(2),
        )?;
        if PathBuf::from(git.text(&["rev-parse", "--show-toplevel"])?).canonicalize()? != root
            || PathBuf::from(git.text(&[
                "rev-parse",
                "--path-format=absolute",
                "--git-common-dir",
            ])?)
            .canonicalize()?
                != common
        {
            bail!("Git observation repository mismatch");
        }
        let git_dir =
            PathBuf::from(git.text(&["rev-parse", "--absolute-git-dir"])?).canonicalize()?;
        if !git_dir.starts_with(common.join("worktrees")) {
            bail!("Not a retained ISO worktree");
        }
        let common_pointer = pointer(&git_dir.join("commondir"))?;
        let git_dir_identity = identity(&git_dir)?;
        Ok(Self {
            root: root.into(),
            common: common.into(),
            identities,
            git_pointer,
            git_dir,
            common_pointer,
            git_dir_identity,
        })
    }
    fn check(&self) -> Result<()> {
        let current = [
            identity(&self.root)?,
            identity(&self.root.join(".git"))?,
            identity(&self.common)?,
        ];
        if current != self.identities
            || self.root.canonicalize()? != self.root
            || self.common.canonicalize()? != self.common
            || pointer(&self.root.join(".git"))? != self.git_pointer
            || pointer(&self.git_dir.join("commondir"))? != self.common_pointer
            || identity(&self.git_dir)? != self.git_dir_identity
        {
            bail!("Git observation identity changed");
        }
        Ok(())
    }
    fn sample(&self, deadline: Duration) -> Result<BTreeMap<String, String>> {
        self.check()?;
        let git = crate::review::GitReader::for_observation(&self.root, Instant::now() + deadline)?
            .whole_deadline();
        let top = PathBuf::from(git.text(&["rev-parse", "--show-toplevel"])?).canonicalize()?;
        let common = PathBuf::from(git.text(&[
            "rev-parse",
            "--path-format=absolute",
            "--git-common-dir",
        ])?)
        .canonicalize()?;
        if top != self.root || common != self.common {
            bail!("Git observation repository mismatch");
        }
        let raw = git.bytes(&[
            "-c",
            "status.renames=false",
            "status",
            "--porcelain=v2",
            "-z",
            "--untracked-files=all",
            "--ignore-submodules=all",
        ])?;
        let files = porcelain(&raw)?;
        if git.has_filtered_tracked_files()? {
            // Disabling clean/process filters can make a logically clean file
            // look dirty. Withhold the sample rather than run repository code
            // or publish a status that ordinary Git would not report.
            bail!("Git status requires a disabled content filter");
        }
        self.check()?;
        // Verify repository redirection did not change while Git was sampling.
        if PathBuf::from(git.text(&["rev-parse", "--path-format=absolute", "--git-common-dir"])?)
            .canonicalize()?
            != self.common
        {
            bail!("Git observation repository changed");
        }
        Ok(files)
    }
}

pub(crate) fn porcelain(raw: &[u8]) -> Result<BTreeMap<String, String>> {
    if !raw.is_empty() && !raw.ends_with(&[0]) {
        bail!("Truncated porcelain status");
    }
    let mut files: BTreeMap<String, String> = BTreeMap::new();
    for record in raw.split(|b| *b == 0).filter(|r| !r.is_empty()) {
        let (xy, path) = match record.first() {
            Some(b'1') => {
                let fields: Vec<_> = record.splitn(9, |b| *b == b' ').collect();
                if fields.len() != 9 || !valid_xy(fields[1]) {
                    bail!("Malformed porcelain entry");
                }
                (fields[1], fields[8])
            }
            Some(b'u') => {
                let fields: Vec<_> = record.splitn(11, |b| *b == b' ').collect();
                if fields.len() != 11 || !valid_xy(fields[1]) {
                    bail!("Malformed conflict entry");
                }
                (fields[1], fields[10])
            }
            Some(b'?') if record.starts_with(b"? ") => (&b"??"[..], &record[2..]),
            _ => bail!("Unsupported porcelain entry"),
        };
        let id = STANDARD.encode(path);
        if !crate::activity::safe_file_id(&id)
            || path
                .split(|b| *b == b'/')
                .any(|p| p.eq_ignore_ascii_case(b".git"))
        {
            bail!("Unsafe porcelain path");
        }
        let state = std::str::from_utf8(xy)?;
        if let Some(previous) = files.get(&id) {
            if !matches!((previous.as_str(), state), ("D.", "??") | ("??", "D.")) {
                bail!("Duplicate porcelain path");
            }
            files.insert(id, "D.+??".into());
        } else {
            files.insert(id, state.into());
        }
        if files.len() > FILE_LIMIT {
            bail!("Git status tracking limit");
        }
    }
    Ok(files)
}

fn changes(old: &BTreeMap<String, String>, new: &BTreeMap<String, String>) -> Vec<Metadata> {
    let mut out = Vec::new();
    for (file, state) in new {
        if old.get(file) != Some(state) {
            out.push(metadata(
                "git_status",
                "file_state",
                state,
                Some(file.clone()),
            ));
        }
    }
    for file in old.keys().filter(|id| !new.contains_key(*id)) {
        out.push(metadata(
            "git_status",
            "file_state",
            "clean",
            Some(file.clone()),
        ));
    }
    out
}

#[derive(Default)]
struct CommandState {
    command: Option<String>,
    repo: Option<bool>,
    git_dir_verified: bool,
    environment_verified: bool,
    started: bool,
}
struct TraceReducer {
    binding: Binding,
    prefix: String,
    active: BTreeMap<String, CommandState>,
    completed: BTreeSet<String>,
    disabled: bool,
    /// OG3: which rewriting commands run, for the workspace watcher.
    writing: Arc<crate::git_writing::GitWriting>,
}
/// Reads one datagram already queued, without waiting.
trait QueuedRecv {
    fn recv_from_queue(&self, buf: &mut [u8]) -> std::io::Result<usize>;
}
impl QueuedRecv for UnixDatagram {
    fn recv_from_queue(&self, buf: &mut [u8]) -> std::io::Result<usize> {
        // SAFETY: `buf` is valid for `buf.len()` bytes; MSG_DONTWAIT only makes this
        // one call non-blocking.
        let n = unsafe {
            libc::recv(
                std::os::fd::AsRawFd::as_raw_fd(self),
                buf.as_mut_ptr().cast(),
                buf.len(),
                libc::MSG_DONTWAIT,
            )
        };
        if n < 0 {
            Err(std::io::Error::last_os_error())
        } else {
            Ok(n as usize)
        }
    }
}

/// OG3 review: how often the reader looks for commands whose process is gone.
const REAP_EVERY: Duration = Duration::from_millis(250);

/// The process id Git puts at the end of a Trace2 session id (`…-P<hex>`), of the
/// innermost process (a child's id follows its parent's after a `/`).
fn sid_pid(sid: &str) -> Option<i32> {
    let last = sid.rsplit('/').next()?;
    let (_, hex) = last.rsplit_once("-P")?;
    i32::from_str_radix(hex, 16).ok().filter(|pid| *pid > 0)
}

/// Whether no process has this id (another user's process exists, so counts).
fn gone(pid: i32) -> bool {
    // SAFETY: signal 0 only checks that the process exists; nothing is sent.
    let failed = unsafe { libc::kill(pid, 0) } == -1;
    failed && std::io::Error::last_os_error().raw_os_error() == Some(libc::ESRCH)
}

impl TraceReducer {
    /// OG3 review: a command whose process is gone without its `exit` (killed by a
    /// signal, its trace target disabled by an event over the socket's datagram
    /// limit, a completion dropped in a burst) ends now: `<command>:failed` when it
    /// had started (a moving command relists its worktree), and the workspace
    /// watcher counts writes again after the settle.
    /// The active commands whose process is gone now.
    fn gone_now(&self) -> Vec<String> {
        self.active
            .keys()
            .filter(|sid| sid_pid(sid).is_some_and(gone))
            .cloned()
            .collect()
    }

    /// Ends the commands in `dead` (from `gone_now`, before the queue was read) that
    /// are still active.
    fn reap(&mut self, dead: &[String]) -> Vec<Metadata> {
        let mut out = Vec::new();
        for sid in dead.iter().cloned() {
            let Some(state) = self.active.remove(&sid) else {
                continue;
            };
            if state.started && state.repo == Some(true) && self.binding.check().is_ok() {
                if let Some(command) = &state.command {
                    out.push(metadata(
                        "git_trace2",
                        "git_operation",
                        &format!("{command}:failed"),
                        None,
                    ));
                }
            }
            self.writing.ended(&sid);
            self.completed.insert(sid);
        }
        out
    }

    fn accept(&mut self, raw: &[u8]) -> Vec<Metadata> {
        if self.disabled {
            return vec![];
        }
        if raw.len() > PACKET_LIMIT {
            // A discarded packet may contain a repository-redirection veto.
            self.disabled = true;
            self.active.clear();
            self.writing.clear();
            return vec![metadata("git_trace2", "observer_gap", "packet_limit", None)];
        }
        let Ok(v) = serde_json::from_slice::<serde_json::Value>(raw) else {
            return vec![];
        };
        let Some(sid) = v["sid"].as_str().filter(|s| {
            s.starts_with(&self.prefix)
                && s.len() <= 1024
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"_-.:/".contains(&b))
        }) else {
            return vec![];
        };
        let Some(event) = v["event"].as_str() else {
            return vec![];
        };
        if v["thread"].as_str() != Some("main") || self.completed.contains(sid) {
            return vec![];
        }
        if event == "version" {
            if v["evt"].as_str() != Some("4") || self.active.contains_key(sid) {
                return vec![];
            }
            if self.active.len() >= TRACKING_LIMIT || self.completed.len() >= COMPLETED_LIMIT {
                self.disabled = true;
                self.active.clear();
                self.writing.clear();
                return vec![metadata(
                    "git_trace2",
                    "observer_gap",
                    "tracking_limit",
                    None,
                )];
            }
            self.active.insert(sid.into(), CommandState::default());
            return vec![];
        }
        let Some(state) = self.active.get_mut(sid) else {
            return vec![];
        };
        match event {
            "cmd_name" => {
                // Only canonical command names; argv, aliases and hierarchy are excluded.
                if state.command.is_some() {
                    state.repo = Some(false);
                } else {
                    state.command = v["name"]
                        .as_str()
                        .filter(|name| COMMANDS.contains(name))
                        .map(str::to_owned);
                }
            }
            "def_repo" => {
                let exact = v["repo"].as_u64() == Some(1)
                    && v["worktree"]
                        .as_str()
                        .is_some_and(|p| Path::new(p) == self.binding.root)
                    && self.binding.check().is_ok();
                state.repo = Some(state.repo != Some(false) && exact);
            }
            "def_param" => match v["param"].as_str() {
                Some("GIT_DIR") => {
                    if state.git_dir_verified
                        || v["scope"].as_str() != Some("command")
                        || v["value"]
                            .as_str()
                            .is_none_or(|p| Path::new(p) != self.binding.git_dir)
                    {
                        state.repo = Some(false);
                    } else {
                        state.git_dir_verified = true;
                    }
                }
                Some("GIT_TRACE2_ENV_VARS") => {
                    if state.environment_verified
                        || v["scope"].as_str() != Some("command")
                        || v["value"].as_str() != Some(TRACE_ENV_VARS)
                    {
                        state.repo = Some(false);
                    } else {
                        state.environment_verified = true;
                    }
                }
                Some(
                    "GIT_COMMON_DIR"
                    | "GIT_WORK_TREE"
                    | "GIT_INDEX_FILE"
                    | "GIT_OBJECT_DIRECTORY"
                    | "GIT_ALTERNATE_OBJECT_DIRECTORIES",
                ) => state.repo = Some(false),
                _ => {}
            },
            _ => {}
        }
        let mut out = Vec::new();
        if !state.started && state.repo == Some(true) && state.environment_verified {
            if let Some(command) = &state.command {
                state.started = true;
                self.writing.began(sid, command);
                out.push(metadata(
                    "git_trace2",
                    "git_operation",
                    &format!("{command}:started"),
                    None,
                ));
            }
        }
        if matches!(event, "exit" | "atexit") {
            if state.started && state.repo == Some(true) && self.binding.check().is_ok() {
                if let (Some(command), Some(code)) = (&state.command, v["code"].as_i64()) {
                    out.push(metadata(
                        "git_trace2",
                        "git_operation",
                        &format!(
                            "{command}:{}",
                            if code == 0 { "finished" } else { "failed" }
                        ),
                        None,
                    ));
                }
            }
            self.active.remove(sid);
            self.writing.ended(sid);
            self.completed.insert(sid.into());
            // Several commands may have started below the lifetime bound. Apply
            // it at completion too, before a concurrent batch can exceed it.
            if self.completed.len() >= COMPLETED_LIMIT {
                self.disabled = true;
                self.active.clear();
                self.writing.clear();
                out.push(metadata(
                    "git_trace2",
                    "observer_gap",
                    "tracking_limit",
                    None,
                ));
            }
        }
        out
    }
}

pub struct Observer {
    _directory: crate::private_tmp::Folder,
    stop: Arc<AtomicBool>,
    status_cancel: crate::inspection::Cancellable,
    trace_pressure: Arc<AtomicBool>,
    status_pressure: Arc<AtomicBool>,
    trace_rx: mpsc::Receiver<Metadata>,
    status_rx: mpsc::Receiver<Vec<Metadata>>,
    pending: VecDeque<Metadata>,
    workers: Vec<JoinHandle<()>>,
    pub trace_environment: Option<(String, String)>,
    next_poll: Instant,
    writing: Arc<crate::git_writing::GitWriting>,
}
impl Observer {
    /// OG3: whether Git is rewriting this workspace now (the reader's view, and the
    /// runtime's holds), for the workspace watcher.
    pub fn writing(&self) -> Arc<crate::git_writing::GitWriting> {
        Arc::clone(&self.writing)
    }
}
fn bind_trace_socket(path: &Path) -> std::io::Result<UnixDatagram> {
    let socket = UnixDatagram::bind(path)?;
    // SAFETY: the descriptor is live, the option points to an initialized c_int,
    // and its byte length matches the value. setsockopt does not retain it.
    let result = unsafe {
        libc::setsockopt(
            socket.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_RCVBUF,
            (&TRACE_RECEIVE_BUFFER as *const libc::c_int).cast(),
            std::mem::size_of::<libc::c_int>() as libc::socklen_t,
        )
    };
    if result != 0 {
        return Err(std::io::Error::last_os_error());
    }
    socket.set_read_timeout(Some(Duration::from_millis(20)))?;
    Ok(socket)
}

impl Observer {
    pub fn new(root: &Path, common: &Path) -> Result<Self> {
        let binding = Binding::new(root, common)?;
        let directory = crate::private_tmp::Folder::create("atlas-git-")?;
        let socket_path = directory.path().join("trace.sock");
        let socket = bind_trace_socket(&socket_path)?;
        let stop = Arc::new(AtomicBool::new(false));
        let trace_pressure = Arc::new(AtomicBool::new(false));
        let status_pressure = Arc::new(AtomicBool::new(false));
        let (trace_tx, trace_rx) = mpsc::sync_channel(256);
        let (status_tx, status_rx) = mpsc::sync_channel(2);
        let mut workers = Vec::new();
        let prefix = format!("atlas-{}/", uuid::Uuid::new_v4());
        // Preserve explicitly inherited tracing and configured event targets.
        // Fail closed on a slow/failed configuration probe rather than replace it.
        let inherited_target = [
            "GIT_TRACE2_EVENT",
            "GIT_TRACE2_PARENT_SID",
            "GIT_TRACE2",
            "GIT_TRACE2_PERF",
            "GIT_TRACE2_ENV_VARS",
        ]
        .iter()
        .any(|key| std::env::var_os(key).is_some());
        let target_state = if inherited_target {
            "preserved_target"
        } else {
            match crate::review::GitReader::for_observation(
                root,
                Instant::now() + Duration::from_millis(450),
            )
            .and_then(|git| git.has_trace_configuration())
            {
                Ok(false) => "enabled",
                Ok(true) => "preserved_target",
                Err(_) => "unavailable",
            }
        };
        let target_free = target_state == "enabled";
        let trace_environment = target_free.then(|| {
            (
                format!("af_unix:dgram:{}", socket_path.display()),
                prefix.trim_end_matches('/').into(),
            )
        });
        let initial =
            VecDeque::from([metadata("git_trace2", "observer_state", target_state, None)]);
        let writing = Arc::new(crate::git_writing::GitWriting::default());
        if target_free {
            let stop = stop.clone();
            let pressure = trace_pressure.clone();
            let reducer_writing = Arc::clone(&writing);
            let binding = binding.clone();
            workers.push(std::thread::spawn(move || {
                let mut reducer = TraceReducer {
                    binding,
                    prefix,
                    active: BTreeMap::new(),
                    completed: BTreeSet::new(),
                    disabled: false,
                    writing: reducer_writing,
                };
                let mut buf = [0; PACKET_LIMIT + 1];
                let mut reaped = Instant::now();
                while !stop.load(Ordering::Relaxed) {
                    let events = match socket.recv(&mut buf) {
                        Ok(n) => reducer.accept(&buf[..n]),
                        Err(e)
                            if matches!(
                                e.kind(),
                                std::io::ErrorKind::WouldBlock
                                    | std::io::ErrorKind::TimedOut
                                    | std::io::ErrorKind::Interrupted
                            ) =>
                        {
                            Vec::new()
                        }
                        Err(_) => break,
                    };
                    let events = if reaped.elapsed() >= REAP_EVERY && !reducer.disabled {
                        reaped = Instant::now();
                        // OG3 re-review: what a process sent is queued before its send
                        // returns, so once it is gone everything it sent is here. The
                        // gone are noted first, the queue read whole, and only those
                        // still unfinished then reaped (an `exit` still queued wins).
                        let gone = reducer.gone_now();
                        let mut events = events;
                        while let Ok(n) = socket.recv_from_queue(&mut buf) {
                            events.extend(reducer.accept(&buf[..n]));
                        }
                        events.extend(reducer.reap(&gone));
                        events
                    } else {
                        events
                    };
                    for event in events {
                        if trace_tx.try_send(event).is_err() {
                            pressure.store(true, Ordering::Relaxed);
                        }
                    }
                }
            }));
        } else {
            drop(socket);
        }
        let status_stop = stop.clone();
        let worker_pressure = status_pressure.clone();
        // SK2a review: a sample in progress ends when the observer stops.
        let status_cancel = crate::inspection::Cancellable::default();
        let sampler_cancel = status_cancel.clone();
        workers.push(std::thread::spawn(move || {
            sampler_cancel.run(|| {
                let mut old = BTreeMap::new();
                let mut available = None;
                let mut at_limit = false;
                let mut pace = Pace::default();
                while !status_stop.load(Ordering::Relaxed) {
                    let began = Instant::now();
                    let sample = binding.sample(pace.deadline);
                    let interval = pace
                        .after(
                            began.elapsed(),
                            sample
                                .as_ref()
                                .err()
                                .is_some_and(|e| e.to_string().contains("timed out")),
                        )
                        .max(debug_status_interval());
                    let now_available = sample.is_ok();
                    let now_at_limit = sample
                        .as_ref()
                        .err()
                        .is_some_and(|e| e.to_string() == "Git status tracking limit");
                    let mut batch = if available != Some(now_available) {
                        vec![metadata(
                            "git_status",
                            "observer_state",
                            if now_available {
                                "available"
                            } else {
                                "unavailable"
                            },
                            None,
                        )]
                    } else {
                        vec![]
                    };
                    if let Ok(new) = &sample {
                        batch.extend(changes(&old, new));
                    }
                    if now_at_limit && !at_limit {
                        batch.push(metadata(
                            "git_status",
                            "observer_gap",
                            "tracking_limit",
                            None,
                        ));
                    }
                    if !batch.is_empty() {
                        if status_tx.try_send(batch).is_ok() {
                            available = Some(now_available);
                            at_limit = now_at_limit;
                            if let Ok(new) = sample {
                                old = new;
                            }
                        } else {
                            worker_pressure.store(true, Ordering::Relaxed);
                        }
                    }
                    let until = began + interval;
                    while !status_stop.load(Ordering::Relaxed) && Instant::now() < until {
                        std::thread::sleep(Duration::from_millis(20));
                    }
                }
            })
        }));
        // Keep initial state publication inside the same bounded poll contract.
        Ok(Self {
            writing,
            _directory: directory,
            stop,
            status_cancel,
            trace_pressure,
            status_pressure,
            trace_rx,
            status_rx,
            pending: initial,
            workers,
            trace_environment,
            next_poll: Instant::now(),
        })
    }
    pub fn poll(&mut self) -> Vec<Metadata> {
        if Instant::now() < self.next_poll {
            return vec![];
        }
        self.next_poll = Instant::now() + Duration::from_millis(50);
        let mut out = Vec::new();
        if self.trace_pressure.swap(false, Ordering::Relaxed) {
            out.push(metadata(
                "git_trace2",
                "observer_gap",
                "queue_pressure",
                None,
            ));
        }
        if self.status_pressure.swap(false, Ordering::Relaxed) {
            out.push(metadata(
                "git_status",
                "observer_gap",
                "queue_pressure",
                None,
            ));
        }
        for _ in 0..8 {
            if let Ok(event) = self.trace_rx.try_recv() {
                out.push(event);
            }
            if self.pending.is_empty() {
                if let Ok(batch) = self.status_rx.try_recv() {
                    self.pending.extend(batch);
                }
            }
            if let Some(event) = self.pending.pop_front() {
                out.push(event);
            }
        }
        out
    }
}

impl Drop for Observer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        // A sample's `git status` ends now (its process group), not at its
        // deadline: the supervisor's exit waits for this join.
        self.status_cancel.cancel();
        for worker in self.workers.drain(..) {
            let _ = worker.join();
        }
    }
}

/// SK2c: a debug build's test knob holding the Git status sampler off
/// (`ATLAS_DEBUG_GIT_STATUS_INTERVAL_MS`), so a test sees what the workspace
/// watcher alone reports. Zero in release builds.
fn debug_status_interval() -> Duration {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_DEBUG_GIT_STATUS_INTERVAL_MS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        return Duration::from_millis(ms);
    }
    Duration::ZERO
}

/// SK2a: how a task's Git status sampler keeps pace with what `git status`
/// costs: each sample at least `MIN_INTERVAL` after the last began, and at
/// least `COST_TIMES` its own time (a 100,000-file worktree takes seconds on a
/// busy Mac), so samplers take at most a quarter of a core each. The deadline
/// grows with the samples' time, so a slow but working `git status` isn't
/// cut off (and its task called blind) on every sample; the first sample has
/// the longest, its cost being unknown. A sample's commands may take the whole
/// deadline (`GitReader::whole_deadline`), and stopping the observer ends one
/// in progress (`Cancellable`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Pace {
    deadline: Duration,
}

impl Pace {
    const MIN_INTERVAL: Duration = Duration::from_secs(2);
    const COST_TIMES: u32 = 4;
    const MIN_DEADLINE: Duration = Duration::from_secs(2);
    const MAX_DEADLINE: Duration = Duration::from_secs(10);

    /// After a sample that took `took` (and timed out, or not): how long from
    /// its start to the next, and the next one's deadline.
    fn after(&mut self, took: Duration, timed_out: bool) -> Duration {
        self.deadline = if timed_out {
            (self.deadline * 2).min(Self::MAX_DEADLINE)
        } else {
            (took * Self::COST_TIMES).clamp(Self::MIN_DEADLINE, Self::MAX_DEADLINE)
        };
        Self::MIN_INTERVAL.max(took * Self::COST_TIMES)
    }
}

impl Default for Pace {
    fn default() -> Self {
        Self {
            deadline: Self::MAX_DEADLINE,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_sampler_keeps_pace_with_what_git_status_costs() {
        // SK2a: a fast sample every 2 s; a 1.5 s one every 6 s, with a 6 s
        // deadline; a timed-out one doubles its deadline, up to 10 s.
        let mut pace = Pace::default();
        assert_eq!(
            pace.deadline,
            Duration::from_secs(10),
            "the first's cost is unknown"
        );
        assert_eq!(
            pace.after(Duration::from_millis(100), false),
            Duration::from_secs(2)
        );
        assert_eq!(pace.deadline, Duration::from_secs(2));
        assert_eq!(
            pace.after(Duration::from_millis(1_500), false),
            Duration::from_secs(6)
        );
        assert_eq!(pace.deadline, Duration::from_secs(6));
        assert_eq!(
            pace.after(Duration::from_secs(6), true),
            Duration::from_secs(24)
        );
        assert_eq!(pace.deadline, Duration::from_secs(10));
        pace.after(Duration::from_secs(10), true);
        assert_eq!(pace.deadline, Duration::from_secs(10), "at most 10 s");
        assert_eq!(
            pace.after(Duration::from_millis(200), false),
            Duration::from_secs(2)
        );
        assert_eq!(pace.deadline, Duration::from_secs(2), "back as it recovers");
    }
    use serde_json::json;
    use std::process::Command;
    // macOS reports ENOBUFS rather than blocking a Git datagram writer when the
    // receiver is temporarily unscheduled. Linux also has a separate packet-
    // count cap, so this regression exercises the affected supported platform.
    #[cfg(target_os = "macos")]
    #[test]
    fn trace_socket_retains_completion_through_an_undrained_command_burst() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("trace.sock");
        let receiver = bind_trace_socket(&path).unwrap();
        let sender = UnixDatagram::unbound().unwrap();
        sender.set_nonblocking(true).unwrap();
        let packets: Vec<_> = (0..49)
            .map(|sequence| {
                serde_json::to_vec(&json!({
                    "event": if sequence == 48 { "exit" } else { "data" },
                    "sequence": sequence,
                    "padding": "x".repeat(450)
                }))
                .unwrap()
            })
            .collect();
        // No receive worker runs until the whole command, including its exit,
        // has been sent. This models a scheduler pause without timing sleeps.
        for packet in &packets {
            assert_eq!(sender.send_to(packet, &path).unwrap(), packet.len());
        }
        let mut buffer = [0; PACKET_LIMIT + 1];
        for packet in packets {
            let count = receiver.recv(&mut buffer).unwrap();
            assert_eq!(&buffer[..count], packet);
        }
    }
    fn fixture() -> (tempfile::TempDir, Binding) {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let repo = root.join("source");
        let run = |args: &[&str]| {
            assert!(Command::new(crate::platform::git())
                .args(args)
                .current_dir(&root)
                .output()
                .unwrap()
                .status
                .success())
        };
        run(&["init", "-q", "-b", "main", "source"]);
        run(&[
            "-C",
            "source",
            "-c",
            "user.name=Fixture",
            "-c",
            "user.email=fixture@example.invalid",
            "commit",
            "-qm",
            "fixture",
            "--allow-empty",
        ]);
        run(&[
            "-C",
            "source",
            "worktree",
            "add",
            "-qb",
            "task",
            "../workspace",
        ]);
        let binding = Binding::new(&root.join("workspace"), &repo.join(".git")).unwrap();
        (dir, binding)
    }
    fn reducer(binding: Binding) -> TraceReducer {
        TraceReducer {
            binding,
            prefix: "atlas-owner/".into(),
            active: BTreeMap::new(),
            completed: BTreeSet::new(),
            disabled: false,
            writing: Default::default(),
        }
    }
    fn send(
        r: &mut TraceReducer,
        sid: &str,
        event: &str,
        fields: serde_json::Value,
    ) -> Vec<Metadata> {
        let mut v = fields;
        v["sid"] = json!(sid);
        v["event"] = json!(event);
        v["thread"] = json!("main");
        r.accept(&serde_json::to_vec(&v).unwrap())
    }
    #[test]
    fn porcelain_preserves_raw_paths_and_separates_index_and_worktree() {
        let mut raw = b"1 MM N... 100644 100644 100644 abc def path with\nnewline\0? raw-".to_vec();
        raw.extend([0xff, 0]);
        let entries = porcelain(&raw).unwrap();
        assert_eq!(entries[&STANDARD.encode(b"path with\nnewline")], "MM");
        assert_eq!(entries[&STANDARD.encode(b"raw-\xff")], "??");
        let conflict = b"u UU N... 100644 100644 100644 100644 a b c conflict\0";
        assert_eq!(
            porcelain(conflict).unwrap()[&STANDARD.encode(b"conflict")],
            "UU"
        );
        let replacement = b"1 D. N... 100644 000000 000000 abc def old\0? old\0";
        assert_eq!(
            porcelain(replacement).unwrap()[&STANDARD.encode(b"old")],
            "D.+??"
        );
    }
    #[test]
    fn porcelain_refuses_truncation_duplicates_renames_and_unsafe_paths() {
        for raw in [
            &b"? a"[..],
            b"? a\0? a\0",
            b"? ../outside\0",
            b"? .git/config\0",
            b"2 R. unsupported\0",
            b"1 XX N... 1 1 1 a b path\0",
        ] {
            assert!(porcelain(raw).is_err());
        }
        let raw = (0..=FILE_LIMIT)
            .flat_map(|n| format!("? file-{n}\0").into_bytes())
            .collect::<Vec<_>>();
        assert!(porcelain(&raw).is_err());
    }
    #[test]
    fn unchanged_status_never_manufactures_events_and_clean_is_a_transition() {
        let old = BTreeMap::from([("YWJj".into(), "M.".into())]);
        assert!(changes(&old, &old).is_empty());
        let events = changes(&old, &BTreeMap::new());
        assert_eq!(events[0].value, "clean");
        assert_eq!(events[0].file_id.as_deref(), Some("YWJj"));
    }
    /// A Git alias in the fixture's repository that sleeps `seconds` (a unique
    /// argument, so `pgrep` finds only it).
    fn slow_alias(binding: &Binding, seconds: &str) {
        assert!(Command::new(crate::platform::git())
            .arg("-C")
            .arg(&binding.root)
            .args(["config", "alias.slow", &format!("!sleep {seconds}")])
            .status()
            .unwrap()
            .success());
    }
    fn sleeping(seconds: &str) -> bool {
        Command::new("/usr/bin/pgrep")
            .args(["-f", &format!("^sleep {seconds}$")])
            .output()
            .unwrap()
            .status
            .success()
    }
    #[test]
    fn stopping_ends_a_slow_samples_git_at_once() {
        // SK2a review: a supervisor's exit joins its sampler, within the
        // runtime's 3 s; a `git status` taking seconds ends when it stops,
        // its process group too.
        let (_dir, binding) = fixture();
        let seconds = format!("30.{}", std::process::id());
        slow_alias(&binding, &seconds);
        let cancel = crate::inspection::Cancellable::default();
        let worker = {
            let (cancel, root) = (cancel.clone(), binding.root.clone());
            std::thread::spawn(move || {
                cancel.run(|| {
                    crate::review::GitReader::for_observation(
                        &root,
                        Instant::now() + Duration::from_secs(20),
                    )
                    .unwrap()
                    .whole_deadline()
                    .text(&["slow"])
                })
            })
        };
        let deadline = Instant::now() + Duration::from_secs(5);
        while !sleeping(&seconds) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(sleeping(&seconds), "the slow command runs");
        let stopped = Instant::now();
        cancel.cancel();
        assert!(worker.join().unwrap().is_err());
        assert!(
            stopped.elapsed() < Duration::from_secs(1),
            "{:?}",
            stopped.elapsed()
        );
        std::thread::sleep(Duration::from_millis(100));
        assert!(!sleeping(&seconds), "its process group ended with it");
    }
    #[test]
    fn a_samples_command_may_take_its_whole_deadline() {
        // SK2a review: not the 5 s each command of other readers has, so a
        // 6 s `git status` isn't cut off on every sample.
        let (_dir, binding) = fixture();
        slow_alias(&binding, &format!("5.5{}", std::process::id()));
        let reader = || {
            crate::review::GitReader::for_observation(
                &binding.root,
                Instant::now() + Duration::from_secs(10),
            )
            .unwrap()
        };
        assert!(reader().whole_deadline().text(&["slow"]).is_ok());
        assert!(reader().text(&["slow"]).is_err(), "5 s by default");
    }
    #[test]
    fn binding_detects_pointer_redirection_and_worktree_replacement() {
        let (_dir, binding) = fixture();
        assert!(binding.sample(Pace::MIN_DEADLINE).unwrap().is_empty());
        fs::write(binding.root.join(".git"), "gitdir: /foreign\n").unwrap();
        assert!(binding.check().is_err());
        assert!(binding.sample(Pace::MIN_DEADLINE).is_err());
        fs::write(binding.root.join(".git"), &binding.git_pointer).unwrap();
        assert!(binding.check().is_ok());
        let moved = binding.root.with_extension("old");
        fs::rename(&binding.root, &moved).unwrap();
        fs::create_dir(&binding.root).unwrap();
        fs::write(binding.root.join(".git"), &binding.git_pointer).unwrap();
        assert!(binding.check().is_err());
    }
    #[test]
    fn trace_requires_version_owner_repo_and_excludes_raw_arguments() {
        let (_dir, binding) = fixture();
        let root = binding.root.clone();
        let mut r = reducer(binding);
        let sid = "atlas-owner/process";
        assert!(send(&mut r, sid, "cmd_name", json!({"name":"commit"})).is_empty());
        assert!(send(&mut r, "foreign/process", "version", json!({"evt":"4"})).is_empty());
        send(&mut r, sid, "version", json!({"evt":"4"}));
        send(
            &mut r,
            sid,
            "start",
            json!({"argv":["git","commit","-m","SECRET"]}),
        );
        send(&mut r, sid, "def_repo", json!({"repo":1,"worktree":root}));
        assert!(send(&mut r, sid, "cmd_name", json!({"name":"commit"})).is_empty());
        let git_dir = r.binding.git_dir.clone();
        send(
            &mut r,
            sid,
            "def_param",
            json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
        );
        let start = send(
            &mut r,
            sid,
            "def_param",
            json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":TRACE_ENV_VARS}),
        );
        assert_eq!(start[0].value, "commit:started");
        let finish = send(&mut r, sid, "exit", json!({"code":0}));
        assert_eq!(finish[0].value, "commit:finished");
        assert!(!serde_json::to_string(&finish).unwrap().contains("SECRET"));
        assert!(send(&mut r, sid, "atexit", json!({"code":0})).is_empty());
        assert!(send(&mut r, sid, "version", json!({"evt":"4"})).is_empty());
    }
    #[test]
    fn trace_concurrency_child_sids_failure_and_foreign_repo_are_independent() {
        let (_dir, binding) = fixture();
        let root = binding.root.clone();
        let mut r = reducer(binding);
        for sid in ["atlas-owner/a", "atlas-owner/a/b", "atlas-owner/foreign"] {
            send(&mut r, sid, "version", json!({"evt":"4"}));
            send(&mut r, sid, "cmd_name", json!({"name":"add"}));
            let git_dir = r.binding.git_dir.clone();
            send(
                &mut r,
                sid,
                "def_param",
                json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
            );
            send(
                &mut r,
                sid,
                "def_param",
                json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":TRACE_ENV_VARS}),
            );
            let path = if sid.ends_with("foreign") {
                PathBuf::from("/outside")
            } else {
                root.clone()
            };
            let events = send(&mut r, sid, "def_repo", json!({"repo":1,"worktree":path}));
            assert_eq!(events.len(), usize::from(!sid.ends_with("foreign")));
        }
        assert_eq!(
            send(&mut r, "atlas-owner/a/b", "exit", json!({"code":1}))[0].value,
            "add:failed"
        );
        assert!(send(&mut r, "atlas-owner/foreign", "exit", json!({"code":0})).is_empty());
        assert_eq!(
            send(&mut r, "atlas-owner/a", "exit", json!({"code":0}))[0].value,
            "add:finished"
        );
    }
    #[test]
    fn a_command_whose_process_is_gone_without_its_exit_ends_and_fails() {
        let (_dir, binding) = fixture();
        let root = binding.root.clone();
        let mut r = reducer(binding);
        let writing = Arc::clone(&r.writing);
        // A process that has ended: its id is free (a reuse within the test is
        // vanishingly unlikely).
        let mut child = std::process::Command::new("/usr/bin/true").spawn().unwrap();
        let pid = child.id();
        child.wait().unwrap();
        let alive = std::process::id();
        for (sid, command) in [
            (
                format!("atlas-owner/20261121T000000.000000Z-H00000000-P{pid:08x}"),
                "merge",
            ),
            (
                format!("atlas-owner/20261121T000000.000000Z-H00000000-P{alive:08x}"),
                "checkout",
            ),
        ] {
            send(&mut r, &sid, "version", json!({"evt":"4"}));
            send(&mut r, &sid, "cmd_name", json!({"name":command}));
            let git_dir = r.binding.git_dir.clone();
            send(
                &mut r,
                &sid,
                "def_param",
                json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
            );
            send(
                &mut r,
                &sid,
                "def_param",
                json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":TRACE_ENV_VARS}),
            );
            assert_eq!(
                send(&mut r, &sid, "def_repo", json!({"repo":1,"worktree":root}))[0].value,
                format!("{command}:started")
            );
        }
        assert!(writing.writing(Instant::now()));
        let gone = r.gone_now();
        let reaped = r.reap(&gone);
        assert_eq!(
            reaped.iter().map(|m| m.value.as_str()).collect::<Vec<_>>(),
            ["merge:failed"]
        );
        // The live one still counts; once it exits, the settle is all that is left.
        assert!(writing.writing(Instant::now()));
        let live = format!("atlas-owner/20261121T000000.000000Z-H00000000-P{alive:08x}");
        send(&mut r, &live, "exit", json!({"code":0}));
        assert!(!writing
            .writing(Instant::now() + crate::git_writing::settle() + Duration::from_millis(1)));
        let gone = r.gone_now();
        assert!(r.reap(&gone).is_empty());
        // A dead process whose `exit` was still queued when it was found gone: the
        // queue is read before the reap, so it finishes, and isn't reaped.
        let late = format!("atlas-owner/20261121T000000.000000Z-H00000001-P{pid:08x}");
        send(&mut r, &late, "version", json!({"evt":"4"}));
        send(&mut r, &late, "cmd_name", json!({"name":"commit"}));
        let git_dir = r.binding.git_dir.clone();
        send(
            &mut r,
            &late,
            "def_param",
            json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
        );
        send(
            &mut r,
            &late,
            "def_param",
            json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":TRACE_ENV_VARS}),
        );
        send(&mut r, &late, "def_repo", json!({"repo":1,"worktree":root}));
        let gone = r.gone_now();
        assert_eq!(gone, std::slice::from_ref(&late));
        assert_eq!(
            send(&mut r, &late, "exit", json!({"code":0}))[0].value,
            "commit:finished"
        );
        assert!(r.reap(&gone).is_empty(), "already finished");
        assert_eq!(
            sid_pid("a/b/20261121T000000.000000Z-Hff-P0000002a"),
            Some(42)
        );
        assert_eq!(sid_pid("atlas-owner/no-pid"), None);
    }
    #[test]
    fn trace_input_tracking_and_lifetime_bounds_fail_advisory() {
        let (_dir, binding) = fixture();
        let mut r = reducer(binding.clone());
        assert_eq!(
            r.accept(&vec![b'x'; PACKET_LIMIT + 1])[0].value,
            "packet_limit"
        );
        assert!(r.disabled);
        assert!(send(
            &mut r,
            "atlas-owner/after-gap",
            "version",
            json!({"evt":"4"})
        )
        .is_empty());
        let mut r = reducer(binding);
        assert!(r.accept(b"not JSON").is_empty());
        send(&mut r, "atlas-owner/wrong", "version", json!({"evt":"5"}));
        assert!(r.active.is_empty());
        for n in 0..TRACKING_LIMIT {
            send(
                &mut r,
                &format!("atlas-owner/{n}"),
                "version",
                json!({"evt":"4"}),
            );
        }
        assert_eq!(
            send(
                &mut r,
                "atlas-owner/overflow",
                "version",
                json!({"evt":"4"})
            )[0]
            .value,
            "tracking_limit"
        );
        assert!(r.disabled && r.active.is_empty());
    }
    #[test]
    fn concurrent_completions_cannot_overrun_lifetime_tracking() {
        let (_dir, binding) = fixture();
        let mut r = reducer(binding);
        for n in 0..4095 {
            r.completed.insert(format!("atlas-owner/old-{n}"));
        }
        for sid in ["atlas-owner/a", "atlas-owner/b"] {
            send(&mut r, sid, "version", json!({"evt":"4"}));
        }
        let mut events = send(&mut r, "atlas-owner/a", "exit", json!({"code":0}));
        events.extend(send(&mut r, "atlas-owner/b", "exit", json!({"code":0})));
        assert!(
            r.completed.len() <= 4096,
            "completed SIDs exceeded the lifetime bound"
        );
        assert!(r.disabled && r.active.is_empty());
        assert!(events.iter().any(|e| e.value == "tracking_limit"));
        assert!(send(&mut r, "atlas-owner/new", "version", json!({"evt":"4"})).is_empty());
    }
    #[test]
    fn trace_requires_complete_environment_and_rejects_repository_redirection() {
        let (_dir, binding) = fixture();
        let root = binding.root.clone();
        let mut r = reducer(binding);
        for (n, param) in [
            "GIT_DIR",
            "GIT_COMMON_DIR",
            "GIT_WORK_TREE",
            "GIT_INDEX_FILE",
            "GIT_OBJECT_DIRECTORY",
            "GIT_ALTERNATE_OBJECT_DIRECTORIES",
            "missing",
            "changed",
        ]
        .iter()
        .enumerate()
        {
            let sid = format!("atlas-owner/{n}");
            send(&mut r, &sid, "version", json!({"evt":"4"}));
            send(&mut r, &sid, "def_repo", json!({"repo":1,"worktree":root}));
            assert!(send(&mut r, &sid, "cmd_name", json!({"name":"status"})).is_empty());
            if *param != "GIT_DIR" {
                let git_dir = r.binding.git_dir.clone();
                send(
                    &mut r,
                    &sid,
                    "def_param",
                    json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
                );
            }
            if *param != "missing" {
                if *param != "changed" {
                    send(
                        &mut r,
                        &sid,
                        "def_param",
                        json!({"scope":"command","param":param,"value":"SECRET_FOREIGN_PATH"}),
                    );
                }
                let list = if *param == "changed" {
                    "GIT_TRACE2_ENV_VARS"
                } else {
                    TRACE_ENV_VARS
                };
                assert!(send(
                    &mut r,
                    &sid,
                    "def_param",
                    json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":list})
                )
                .is_empty());
            }
            assert!(send(&mut r, &sid, "exit", json!({"code":0})).is_empty());
        }
    }
    #[test]
    fn git_contract_rejects_content_and_cross_source_kinds() {
        assert!(valid("git_status", "file_state", ".M"));
        assert!(valid("git_trace2", "git_operation", "merge:failed"));
        for (source, kind, value) in [
            ("git_trace2", "file_state", ".M"),
            ("git_status", "git_operation", "commit:finished"),
            ("git_trace2", "git_operation", "git commit -m SECRET"),
            ("git_status", "file_state", "?? secret"),
            ("git_status", "file_state", ".."),
        ] {
            assert!(!valid(source, kind, value));
        }
    }
}
