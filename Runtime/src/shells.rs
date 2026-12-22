//! T1: the user's own terminals (`terminal.*`): their login shell, in a
//! project's checkout or a task's workspace, in a PTY this runtime owns. Kept
//! in memory only: a terminal is never a task, never in the database, never on
//! the map, in a merge or in a workspace's cleanup. It ends when it is closed,
//! when its shell exits, or with the runtime (on the Mac when Noon quits; on a
//! host when its helper exits). The control loop never blocks on one: output
//! is read and input written on each terminal's own threads, and the loop only
//! takes their buffered state under a short lock.

use anyhow::{bail, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use portable_pty::{native_pty_system, CommandBuilder, MasterPty, PtySize};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, VecDeque},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc, Mutex,
    },
    time::Duration,
};

/// `hello`'s capability for `terminal.*`.
pub const CAPABILITY: &str = "terminals_v1";
/// Terminals whose shell runs, at once.
pub const MAX_RUNNING: usize = 16;
/// Terminals kept, ended ones included (the oldest ended one goes first).
const MAX_KEPT: usize = 32;
/// Output kept per terminal: the newest 1 MiB, as a task's.
const RETENTION: usize = 1024 * 1024;
/// One read from the PTY: one chunk.
const READ_BYTES: usize = 32 * 1024;
/// Chunks kept per terminal: an echo is a chunk of a few bytes, so the count
/// is bounded apart from the bytes.
const RETENTION_CHUNKS: usize = 8192;
/// A page of output, as `session.output`'s.
const PAGE_CHUNKS: usize = 256;
const PAGE_BYTES: usize = 256 * 1024;
/// Input chunks waiting for the shell to read them.
const INPUT_QUEUE: usize = 256;
/// After a close's hang-up, how long the shell and what it runs in front get
/// before they are killed.
const CLOSE_GRACE: Duration = Duration::from_secs(2);
const TITLE_CHARS: usize = 80;

/// What a terminal printed, and whether its shell has exited.
#[derive(Default)]
struct Output {
    chunks: VecDeque<(i64, Vec<u8>)>,
    bytes: usize,
    next_seq: i64,
    dropped_through: i64,
    /// Some once the shell exited: its exit code, or None when a signal ended it.
    exit: Option<Option<i32>>,
}

impl Output {
    /// Each read is a chunk of its own: a chunk once served never changes.
    fn push(&mut self, data: &[u8]) {
        self.next_seq += 1;
        self.chunks.push_back((self.next_seq, data.to_vec()));
        self.bytes += data.len();
        while (self.bytes > RETENTION || self.chunks.len() > RETENTION_CHUNKS)
            && self.chunks.len() > 1
        {
            let (seq, chunk) = self.chunks.pop_front().expect("more than one chunk");
            self.bytes -= chunk.len();
            self.dropped_through = seq;
        }
    }

    /// The output after `after`, as `session.output` pages it, with whether
    /// the shell has ended and its exit code.
    fn page(&self, after: i64) -> Value {
        let start = self.chunks.partition_point(|(seq, _)| *seq <= after);
        let (mut chunks, mut size, mut more) = (Vec::new(), 0, false);
        for (seq, data) in self.chunks.range(start..) {
            if chunks.len() == PAGE_CHUNKS || size >= PAGE_BYTES {
                more = true;
                break;
            }
            size += data.len();
            chunks.push(json!({"seq": seq, "data": STANDARD.encode(data)}));
        }
        json!({
            "chunks": chunks,
            "first_available": self.chunks.front().map(|(seq, _)| *seq),
            "retention_bytes": RETENTION,
            "truncated": after < self.dropped_through,
            "more": more,
            "ended": self.exit.is_some(),
            "exit_code": self.exit.flatten(),
        })
    }

    fn has_after(&self, after: i64) -> bool {
        self.chunks.back().is_some_and(|(seq, _)| *seq > after)
    }
}

/// Where a terminal starts, resolved by the server from a project or task.
pub struct Place {
    /// The request's `root`, echoed in listings.
    pub root: Value,
    pub folder: PathBuf,
}

struct Shell {
    id: String,
    root: Value,
    folder: PathBuf,
    program: String,
    /// The shell's process (its own session and process group), while known.
    pid: Option<i32>,
    created_at: i64,
    title: String,
    output: Mutex<Output>,
    master: Mutex<Box<dyn MasterPty + Send>>,
    input: mpsc::SyncSender<Vec<u8>>,
    /// The loop was told of new output and hasn't looked yet.
    notified: AtomicBool,
    closing: AtomicBool,
}

impl Shell {
    fn ended(&self) -> bool {
        self.output
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .exit
            .is_some()
    }

    fn describe(&self) -> Value {
        let output = self.output.lock().unwrap_or_else(|e| e.into_inner());
        json!({
            "id": self.id,
            "root": self.root,
            "folder": self.folder.to_string_lossy(),
            "program": self.program,
            "pid": self.pid,
            "title": self.title,
            "created_at": self.created_at,
            "ended": output.exit.is_some(),
            "exit_code": output.exit.flatten(),
        })
    }

    /// Hangs up the terminal as closing a Terminal window does: the shell's
    /// process group and the PTY's foreground group get SIGHUP, and whatever
    /// of them still runs after the grace period is killed (`kill_survivors`),
    /// a program that ignores the hang-up included. Never waits. Returns the
    /// foreground group it hung up, for shutdown's own wait.
    fn hang_up(self: &Arc<Self>) -> Option<i32> {
        if self.closing.swap(true, Ordering::SeqCst) {
            return None;
        }
        let front = self.front_group().filter(|group| Some(*group) != self.pid);
        self.signal_shell(libc::SIGHUP);
        if let Some(group) = front {
            unsafe { libc::killpg(group, libc::SIGHUP) };
        }
        let shell = Arc::clone(self);
        let _ = std::thread::Builder::new()
            .name("atlas-terminal-close".into())
            .spawn(move || {
                std::thread::sleep(CLOSE_GRACE);
                shell.kill_survivors(front);
            });
        front
    }

    /// Signals the shell's process group only while the shell is unreaped:
    /// the waiter marks it ended and reaps it under the same lock, so an id
    /// the system may since have given to another program is never signalled.
    fn signal_shell(&self, signal: i32) {
        let output = self.output.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(group) = self.pid.filter(|pid| *pid > 1 && output.exit.is_none()) {
            unsafe { libc::killpg(group, signal) };
        }
    }

    /// After the grace period: SIGKILL to the shell (while unreaped) and to the
    /// foreground group it hung up, if that group still exists.
    fn kill_survivors(&self, front: Option<i32>) {
        self.signal_shell(libc::SIGKILL);
        if let Some(group) = front.filter(|group| unsafe { libc::killpg(*group, 0) } == 0) {
            unsafe { libc::killpg(group, libc::SIGKILL) };
        }
    }

    /// Whether the shell has ended and the foreground group it hung up is gone.
    fn finished(&self, front: Option<i32>) -> bool {
        self.ended() && front.is_none_or(|group| unsafe { libc::killpg(group, 0) } != 0)
    }

    /// The PTY's foreground process group, while one holds it (not Noon's own).
    fn front_group(&self) -> Option<i32> {
        let group = self
            .master
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .process_group_leader()?;
        (group > 1 && group != unsafe { libc::getpgrp() }).then_some(group)
    }
}

/// The runtime's terminals.
pub struct Shells {
    shells: BTreeMap<String, Arc<Shell>>,
    /// Tells the control loop a terminal printed or ended (once until it looks).
    notify: Arc<dyn Fn(&str) + Send + Sync>,
}

impl Shells {
    pub fn new(notify: impl Fn(&str) + Send + Sync + 'static) -> Self {
        Self {
            shells: BTreeMap::new(),
            notify: Arc::new(notify),
        }
    }

    /// Starts the account's login shell (`-l`, as Terminal does) in
    /// `place.folder`, `cols` × `rows`. A debug runtime runs
    /// `ATLAS_TERMINAL_SHELL` instead, without arguments, so tests don't read
    /// a user's profile.
    pub fn open(&mut self, id: &str, place: Place, cols: u16, rows: u16) -> Result<Value> {
        #[cfg(debug_assertions)]
        if let Some(program) = std::env::var_os("ATLAS_TERMINAL_SHELL") {
            return self.start(id, place, cols, rows, Path::new(&program), &[]);
        }
        let shell = crate::login_env::login_shell();
        self.start(id, place, cols, rows, &shell, &["-l"])
    }

    fn start(
        &mut self,
        id: &str,
        place: Place,
        cols: u16,
        rows: u16,
        program: &Path,
        args: &[&str],
    ) -> Result<Value> {
        if id.is_empty()
            || id.len() > 128
            || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        {
            bail!("A terminal's id is 1-128 letters, digits and dashes");
        }
        if self.shells.contains_key(id) {
            bail!("A terminal with this id is already open");
        }
        if self.running() >= MAX_RUNNING {
            bail!(
                "Noon runs at most {MAX_RUNNING} terminals at once. Close one, then open this one."
            );
        }
        if !place.folder.is_dir() {
            bail!("The folder no longer exists");
        }
        self.evict_ended();
        let size = PtySize {
            rows: rows.clamp(2, 500),
            cols: cols.clamp(2, 1000),
            pixel_width: 0,
            pixel_height: 0,
        };
        let pair = native_pty_system()
            .openpty(size)
            .map_err(|e| anyhow::anyhow!("Couldn't open a terminal: {e}"))?;
        let mut command = CommandBuilder::new(program);
        command.args(args);
        command.cwd(&place.folder);
        command.env_clear();
        for (name, value) in environment() {
            command.env(name, value);
        }
        let mut child = pair
            .slave
            .spawn_command(command)
            .map_err(|e| anyhow::anyhow!("Couldn't start the shell: {e}"))?;
        drop(pair.slave);
        let pid = child.process_id().map(|pid| pid as i32);
        let reader = pair
            .master
            .try_clone_reader()
            .context("Couldn't read the terminal")?;
        let writer = pair
            .master
            .take_writer()
            .context("Couldn't write to the terminal")?;
        let (input, queued) = mpsc::sync_channel::<Vec<u8>>(INPUT_QUEUE);
        let name = program
            .file_name()
            .map_or_else(String::new, |n| n.to_string_lossy().into_owned());
        let folder_name = place
            .folder
            .file_name()
            .map_or_else(String::new, |n| n.to_string_lossy().into_owned());
        let title: String = format!("{name} · {folder_name}")
            .chars()
            .take(TITLE_CHARS)
            .collect();
        let shell = Arc::new(Shell {
            id: id.to_owned(),
            root: place.root,
            folder: place.folder,
            program: program.to_string_lossy().into_owned(),
            pid,
            created_at: crate::protocol::now(),
            title,
            output: Mutex::new(Output::default()),
            master: Mutex::new(pair.master),
            input,
            notified: AtomicBool::new(false),
            closing: AtomicBool::new(false),
        });
        let spawned = (|| -> std::io::Result<()> {
            let (reading, notify) = (Arc::clone(&shell), Arc::clone(&self.notify));
            std::thread::Builder::new()
                .name("atlas-terminal-read".into())
                .spawn(move || read_output(reading, reader, notify))?;
            std::thread::Builder::new()
                .name("atlas-terminal-write".into())
                .spawn(move || write_input(writer, queued))?;
            let (waiting, notify) = (Arc::clone(&shell), Arc::clone(&self.notify));
            std::thread::Builder::new()
                .name("atlas-terminal-wait".into())
                .spawn(move || {
                    // Waits for the exit without reaping, then reaps and marks it
                    // ended under the output lock, which `signal_shell` holds too.
                    // Only an exit `waitid` confirmed is reaped under the lock: a
                    // `wait` that could block never holds it.
                    let exited = waiting.pid.is_some_and(|pid| loop {
                        let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
                        let flags = libc::WEXITED | libc::WNOWAIT;
                        if unsafe { libc::waitid(libc::P_PID, pid as libc::id_t, &mut info, flags) }
                            == 0
                        {
                            break true;
                        }
                        if std::io::Error::last_os_error().raw_os_error() != Some(libc::EINTR) {
                            break false;
                        }
                    });
                    let (status, mut output) = if exited {
                        let output = waiting.output.lock().unwrap_or_else(|e| e.into_inner());
                        (child.wait(), output)
                    } else {
                        let status = child.wait();
                        (
                            status,
                            waiting.output.lock().unwrap_or_else(|e| e.into_inner()),
                        )
                    };
                    let code = status
                        .ok()
                        .and_then(|s| s.signal().is_none().then(|| s.exit_code() as i32));
                    output.exit = Some(code);
                    drop(output);
                    tell(&waiting, &notify);
                })?;
            Ok(())
        })();
        if let Err(error) = spawned {
            shell.hang_up();
            bail!("Couldn't start the terminal's threads: {error}");
        }
        let described = shell.describe();
        self.shells.insert(id.to_owned(), shell);
        Ok(described)
    }

    fn get(&self, id: &str) -> Result<&Arc<Shell>> {
        self.shells
            .get(id)
            .context("No such terminal; it was closed")
    }

    /// A page of `id`'s output after `after`.
    pub fn page(&self, id: &str, after: i64) -> Result<Value> {
        let shell = self.get(id)?;
        Ok(shell
            .output
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .page(after))
    }

    /// Whether a waited poll can be answered now: output after `after`, or the end.
    pub fn ready(&self, id: &str, after: i64) -> bool {
        self.shells.get(id).is_none_or(|shell| {
            let output = shell.output.lock().unwrap_or_else(|e| e.into_inner());
            output.exit.is_some() || output.has_after(after)
        })
    }

    /// The loop looked at `id`: the next output tells it again.
    pub fn seen(&self, id: &str) {
        if let Some(shell) = self.shells.get(id) {
            shell.notified.store(false, Ordering::SeqCst);
        }
    }

    /// Queues input for the shell, in order; refused once the queue is full
    /// (the shell isn't reading) or the shell has ended.
    pub fn input(&self, id: &str, data: Vec<u8>) -> Result<()> {
        let shell = self.get(id)?;
        if shell.ended() {
            bail!("The terminal's shell has exited");
        }
        match shell.input.try_send(data) {
            Ok(()) => Ok(()),
            Err(mpsc::TrySendError::Full(_)) => {
                Err(crate::protocol::Busy("The terminal isn't reading its input; try again").into())
            }
            Err(mpsc::TrySendError::Disconnected(_)) => bail!("The terminal no longer takes input"),
        }
    }

    pub fn resize(&self, id: &str, cols: u16, rows: u16) -> Result<()> {
        let shell = self.get(id)?;
        let size = PtySize {
            rows: rows.clamp(2, 500),
            cols: cols.clamp(2, 1000),
            pixel_width: 0,
            pixel_height: 0,
        };
        shell
            .master
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .resize(size)
            .map_err(|e| anyhow::anyhow!("Couldn't resize the terminal: {e}"))
    }

    /// Closes `id`: it hangs up, and is forgotten at once.
    pub fn close(&mut self, id: &str) -> Result<()> {
        let shell = self
            .shells
            .remove(id)
            .context("No such terminal; it was closed")?;
        shell.hang_up();
        Ok(())
    }

    /// TL1: what a path printed in `id` may be relative to: the working folders
    /// of its foreground program and its shell, by process id, likeliest first,
    /// and the folder it started in. Ids only: macOS reads a working folder's
    /// disk to name it, which a dead mount blocks, and this is the control loop.
    pub fn folders(&self, id: &str) -> Result<(Vec<u32>, PathBuf)> {
        let shell = self.get(id)?;
        let running = [shell.front_group(), shell.pid.filter(|_| !shell.ended())];
        let mut pids: Vec<u32> = running
            .into_iter()
            .flatten()
            .map(|pid| pid as u32)
            .collect();
        pids.dedup();
        Ok((pids, shell.folder.clone()))
    }

    pub fn list(&self) -> Vec<Value> {
        self.shells.values().map(|shell| shell.describe()).collect()
    }

    /// Whether a terminal whose shell still runs started in `folder` or inside it
    /// (a workspace being freed).
    pub fn open_in(&self, folder: &Path) -> bool {
        self.shells
            .values()
            .any(|shell| !shell.ended() && shell.folder.starts_with(folder))
    }

    pub fn running(&self) -> usize {
        self.shells.values().filter(|shell| !shell.ended()).count()
    }

    /// Shutdown: every terminal hangs up.
    /// Shutdown: every terminal hangs up; then, within `grace`, the runtime
    /// waits for their shells and foreground programs to end and kills what
    /// remains, so nothing a terminal ran outlives the runtime. Returns at
    /// once when nothing survives the hang-up.
    pub fn close_all(&mut self, grace: Duration) {
        let closing: Vec<(Arc<Shell>, Option<i32>)> = std::mem::take(&mut self.shells)
            .into_values()
            .map(|shell| {
                let front = shell.hang_up();
                (shell, front)
            })
            .collect();
        let deadline = std::time::Instant::now() + grace;
        while std::time::Instant::now() < deadline
            && !closing.iter().all(|(shell, front)| shell.finished(*front))
        {
            std::thread::sleep(Duration::from_millis(20));
        }
        for (shell, front) in &closing {
            shell.kill_survivors(*front);
        }
    }

    fn evict_ended(&mut self) {
        while self.shells.len() >= MAX_KEPT {
            let oldest = self
                .shells
                .values()
                .filter(|shell| shell.ended())
                .min_by_key(|shell| shell.created_at)
                .map(|shell| shell.id.clone());
            match oldest {
                Some(id) => {
                    // Its reader stops too (a detached job may still hold its PTY).
                    if let Some(shell) = self.shells.remove(&id) {
                        shell.closing.store(true, Ordering::SeqCst);
                    }
                }
                None => break,
            }
        }
    }
}

fn tell(shell: &Shell, notify: &Arc<dyn Fn(&str) + Send + Sync>) {
    if !shell.notified.swap(true, Ordering::SeqCst) {
        notify(&shell.id);
    }
}

fn read_output(
    shell: Arc<Shell>,
    mut reader: Box<dyn Read + Send>,
    notify: Arc<dyn Fn(&str) + Send + Sync>,
) {
    let mut buffer = vec![0u8; READ_BYTES];
    let fd = shell
        .master
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_raw_fd();
    loop {
        // A closed terminal's reader stops once its shell has ended, even while a
        // background job still holds the PTY (its read would never return).
        if let Some(fd) = fd {
            let mut poll = libc::pollfd {
                fd,
                events: libc::POLLIN,
                revents: 0,
            };
            let ready = unsafe { libc::poll(&mut poll, 1, 250) } != 0;
            // Asked before each read too: a job that keeps printing doesn't keep it.
            if shell.closing.load(Ordering::SeqCst) && shell.ended() {
                break;
            }
            if !ready {
                continue;
            }
        }
        match reader.read(&mut buffer) {
            Ok(0) => break,
            Ok(n) => {
                shell
                    .output
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .push(&buffer[..n]);
                tell(&shell, &notify);
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => {}
            // Linux reports the shell's end as EIO.
            Err(_) => break,
        }
    }
}

fn write_input(mut writer: Box<dyn Write + Send>, queued: mpsc::Receiver<Vec<u8>>) {
    for data in queued {
        if writer
            .write_all(&data)
            .and_then(|()| writer.flush())
            .is_err()
        {
            break;
        }
    }
}

/// A terminal's environment, as Terminal gives one: the user's login
/// environment once the runtime has read it (never waiting for it), else the
/// basics of the runtime's own; never Noon's own variables. The login shell
/// then reads the user's profile itself.
fn environment() -> Vec<(String, String)> {
    const BASICS: [&str; 9] = [
        "HOME",
        "USER",
        "LOGNAME",
        "PATH",
        "SHELL",
        "TMPDIR",
        "LANG",
        "SSH_AUTH_SOCK",
        "__CF_USER_TEXT_ENCODING",
    ];
    let mut environment: Vec<(String, String)> = if crate::login_env::ready() {
        crate::login_env::environment().unwrap_or_default()
    } else {
        Vec::new()
    };
    if environment.is_empty() {
        environment = std::env::vars()
            .filter(|(name, _)| BASICS.contains(&name.as_str()) || name.starts_with("LC_"))
            .collect();
    }
    environment.retain(|(name, _)| !internal(name));
    for (name, value) in [
        ("TERM", "xterm-256color"),
        ("COLORTERM", "truecolor"),
        ("TERM_PROGRAM", "Noon"),
    ] {
        environment.retain(|(existing, _)| existing != name);
        environment.push((name.to_owned(), value.to_owned()));
    }
    environment
}

/// Noon's own variables, which a user's shell never gets.
fn internal(name: &str) -> bool {
    name.starts_with("ATLAS_") || name.starts_with("NOON_") || name.starts_with("GIT_TRACE2")
}

/// Whether a folder is where a terminal may start: a real folder, not a link.
pub fn usable_folder(folder: &Path) -> bool {
    folder.symlink_metadata().is_ok_and(|m| m.is_dir())
}

#[cfg(test)]
#[path = "shells_tests.rs"]
mod tests;
