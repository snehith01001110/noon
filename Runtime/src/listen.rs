//! SH1: a runtime that outlives its connection. `serve --listen` takes its
//! client from a Unix socket in its data folder (`control.sock`) instead of
//! stdin and stdout, keeps its tasks when the client goes, and serves the next
//! one; `attach` (what ssh runs on a host) starts it when needed and relays
//! stdio to the socket. The newest client wins: the one it displaces reads a
//! `replaced` error and is closed. Locally the app keeps its stdio child.

use anyhow::{bail, Context, Result};
use std::{
    io::{Read, Write},
    os::unix::{
        fs::PermissionsExt,
        net::{UnixListener, UnixStream},
        process::CommandExt,
    },
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

pub const CAPABILITY: &str = "serve_listen_v1";
/// This binary's build (SH2): `NOON_BUILD` as the build scripts set it, which
/// a host's installed runtime must equal; a plain `cargo build` says `-dev`.
pub const BUILD: &str = match option_env!("NOON_BUILD") {
    Some(build) => build,
    None => concat!(env!("CARGO_PKG_VERSION"), "-dev"),
};
pub const SOCKET: &str = "control.sock";
const TERMINAL_SOCKET: &str = "tty.sock";
pub const TERMINAL_LANE: &str = "terminal_lane_v1";
/// With no client and nothing running for this long, the runtime exits.
pub const IDLE_EXIT: Duration = Duration::from_secs(15 * 60);
/// A client that takes no bytes for this long is dropped, so a stalled
/// connection never holds the runtime's responses (they'd otherwise fill).
const WRITE_TIMEOUT: Duration = Duration::from_secs(10);
/// `attach --no-start` found no runtime (Zed's convention: a code shells rarely use).
pub const EXIT_NOT_RUNNING: i32 = 90;
/// `attach --start` couldn't start one.
pub const EXIT_START_FAILED: i32 = 92;

/// The displaced client's last line.
pub const REPLACED: &str = r#"{"id":"","version":1,"error":{"code":"replaced","message":"Another Noon connected to this computer."}}"#;

/// The idle timer's length; debug builds take `ATLAS_IDLE_EXIT_SECS`.
pub fn idle_exit() -> Duration {
    #[cfg(debug_assertions)]
    if let Some(secs) = std::env::var("ATLAS_IDLE_EXIT_SECS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        return Duration::from_secs(secs.max(1));
    }
    IDLE_EXIT
}

struct Client {
    generation: u64,
    /// Writes take this stream's own lock, never the clients' lock: a slow
    /// or stalled client holds only its own writes (review of SH1).
    stream: Arc<Mutex<UnixStream>>,
    /// Another handle on the socket, to close it while a write is blocked.
    control: UnixStream,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Peer {
    Primary(u64),
    Terminal(u64),
}

#[derive(Default)]
struct Connected {
    primary: Option<Client>,
    terminal: Option<Client>,
    terminal_token: Option<String>,
    /// Keep admitted requests valid after the reply socket leaves, until a
    /// primary control fences that channel or another primary takes over.
    terminal_generation: Option<u64>,
    generation: u64,
}

/// The primary client and its optional terminal channel. Whether a primary is present and since when
/// none is are atomics, so the control loop's idle check never waits on a
/// lock that I/O could hold.
pub struct Clients {
    current: Mutex<Connected>,
    base: Instant,
    /// Set, under `current`'s lock, once the runtime is ending: nobody is
    /// admitted after it.
    closed: AtomicBool,
    present: AtomicBool,
    gone_at_ms: AtomicU64,
}

impl Clients {
    fn new() -> Arc<Clients> {
        Arc::new(Clients {
            current: Mutex::new(Connected::default()),
            base: Instant::now(),
            closed: AtomicBool::new(false),
            present: AtomicBool::new(false),
            gone_at_ms: AtomicU64::new(0),
        })
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Connected> {
        self.current.lock().unwrap_or_else(|p| p.into_inner())
    }

    fn now_ms(&self) -> u64 {
        u64::try_from(self.base.elapsed().as_millis()).unwrap_or(u64::MAX)
    }

    /// No client, and for how long.
    pub fn absent_for(&self) -> Option<Duration> {
        if self.present.load(Ordering::SeqCst) {
            return None;
        }
        let gone = self.gone_at_ms.load(Ordering::SeqCst);
        Some(Duration::from_millis(self.now_ms().saturating_sub(gone)))
    }

    /// Admits no other client: the runtime is ending. The one connected stays
    /// for its last replies; one refused sees its connection end and finds no
    /// runtime (or the next one) when it tries again.
    pub fn close(&self) {
        let terminal = {
            let mut current = self.lock();
            self.closed.store(true, Ordering::SeqCst);
            current.terminal.take()
        };
        Self::end(terminal);
    }

    /// `close`, only when no client has been here for `idle`; whether it did.
    /// One step under the lock, so a client is either admitted before it, and
    /// keeps the runtime, or refused.
    pub fn close_idle(&self, idle: Duration) -> bool {
        // The lock is taken only once it's due: the control loop asks each turn.
        if self.absent_for().is_none_or(|gone| gone < idle) {
            return false;
        }
        let _current = self.lock();
        let due = self.absent_for().is_some_and(|gone| gone >= idle);
        if due {
            self.closed.store(true, Ordering::SeqCst);
        }
        due
    }

    /// Writes one response line to the client; a client that can't take it
    /// is dropped. With no client the line is dropped: a reply to a client
    /// that left has no reader (the next one reads state, not old replies).
    fn send_to(&self, peer: Option<Peer>, line: &[u8]) {
        let (peer, stream) = {
            let current = self.lock();
            let selected = match peer {
                Some(Peer::Terminal(epoch)) => {
                    current.terminal.as_ref().filter(|c| c.generation == epoch)
                }
                Some(Peer::Primary(epoch)) => {
                    current.primary.as_ref().filter(|c| c.generation == epoch)
                }
                None => current.primary.as_ref(),
            };
            let Some(client) = selected else {
                return;
            };
            (
                peer.unwrap_or(Peer::Primary(client.generation)),
                Arc::clone(&client.stream),
            )
        };
        let written = {
            let mut stream = stream.lock().unwrap_or_else(|p| p.into_inner());
            stream.write_all(line).and_then(|()| stream.flush()).is_ok()
        };
        if !written {
            self.left_peer(peer);
        }
    }

    pub fn current(&self, peer: Peer) -> bool {
        let current = self.lock();
        match peer {
            Peer::Primary(epoch) => current
                .primary
                .as_ref()
                .is_some_and(|c| c.generation == epoch),
            Peer::Terminal(epoch) => current
                .terminal
                .as_ref()
                .is_some_and(|c| c.generation == epoch),
        }
    }

    pub fn terminal_token(&self, epoch: u64) -> Option<String> {
        let current = self.lock();
        current.primary.as_ref().filter(|c| c.generation == epoch)?;
        current.terminal_token.clone()
    }

    pub fn accepts_terminal_requests(&self, epoch: u64) -> bool {
        self.lock().terminal_generation == Some(epoch)
    }

    pub fn fence_terminal(&self, primary: u64) -> bool {
        let terminal = {
            let mut current = self.lock();
            if current
                .primary
                .as_ref()
                .is_none_or(|client| client.generation != primary)
            {
                return false;
            }
            current.terminal_generation = None;
            current.terminal.take()
        };
        Self::end(terminal);
        true
    }

    pub fn drop_terminal(&self) {
        let terminal = self.lock().terminal.take();
        Self::end(terminal);
    }

    fn admit(&self, stream: UnixStream) -> Option<u64> {
        let control = stream.try_clone().ok()?;
        let (generation, old, terminal) = {
            let mut current = self.lock();
            if self.closed.load(Ordering::SeqCst) {
                return None;
            }
            current.generation += 1;
            let generation = current.generation;
            let client = Client {
                generation,
                stream: Arc::new(Mutex::new(stream)),
                control,
            };
            self.present.store(true, Ordering::SeqCst);
            current.terminal_token = Some(crate::ids::Uuid::new_v4().to_string());
            current.terminal_generation = None;
            (
                generation,
                current.primary.replace(client),
                current.terminal.take(),
            )
        };
        Self::end(terminal);
        if let Some(old) = old {
            diag!("another client connected; the previous one was replaced");
            // Its last line, after any reply being written to it; never
            // holding up the new client.
            std::thread::spawn(move || {
                if let Ok(mut stream) = old.stream.lock() {
                    let _ = stream.write_all(format!("{REPLACED}\n").as_bytes());
                    let _ = stream.flush();
                }
                let _ = old.control.shutdown(std::net::Shutdown::Both);
            });
        }
        Some(generation)
    }

    fn admit_terminal(&self, stream: UnixStream, token: &str) -> Option<Peer> {
        let control = stream.try_clone().ok()?;
        let mut current = self.lock();
        if self.closed.load(Ordering::SeqCst)
            || current.terminal_token.as_deref() != Some(token)
            || current.terminal.is_some()
        {
            return None;
        }
        current.generation += 1;
        let generation = current.generation;
        current.terminal_generation = Some(generation);
        current.terminal = Some(Client {
            generation,
            stream: Arc::new(Mutex::new(stream)),
            control,
        });
        Some(Peer::Terminal(generation))
    }

    fn left_peer(&self, peer: Peer) {
        let (gone, terminal) = {
            let mut current = self.lock();
            match peer {
                Peer::Primary(epoch)
                    if current
                        .primary
                        .as_ref()
                        .is_some_and(|c| c.generation == epoch) =>
                {
                    self.gone_at_ms.store(self.now_ms(), Ordering::SeqCst);
                    self.present.store(false, Ordering::SeqCst);
                    current.terminal_token = None;
                    current.terminal_generation = None;
                    (current.primary.take(), current.terminal.take())
                }
                Peer::Terminal(epoch)
                    if current
                        .terminal
                        .as_ref()
                        .is_some_and(|c| c.generation == epoch) =>
                {
                    (current.terminal.take(), None)
                }
                _ => return,
            }
        };
        Self::end(gone);
        Self::end(terminal);
    }

    fn end(client: Option<Client>) {
        if let Some(client) = client {
            let _ = client.control.shutdown(std::net::Shutdown::Both);
        }
    }
}

/// The peer's user id: only the runtime's own user may connect.
fn peer_uid(stream: &UnixStream) -> Option<libc::uid_t> {
    use std::os::fd::AsRawFd;
    #[cfg(target_os = "linux")]
    {
        let mut credentials: libc::ucred = unsafe { std::mem::zeroed() };
        let mut length = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
        let found = unsafe {
            libc::getsockopt(
                stream.as_raw_fd(),
                libc::SOL_SOCKET,
                libc::SO_PEERCRED,
                (&mut credentials as *mut libc::ucred).cast(),
                &mut length,
            )
        };
        (found == 0).then_some(credentials.uid)
    }
    #[cfg(not(target_os = "linux"))]
    {
        let (mut uid, mut gid) = (0, 0);
        let found = unsafe { libc::getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) };
        (found == 0).then_some(uid)
    }
}

/// Binds `<dir>/control.sock` (0600; the folder is 0700). A socket file left
/// by a runtime that died is replaced only once nothing answers on it; the
/// data folder's lock, already held, says no other runtime serves here.
fn bind(dir: &Path, socket: &str) -> Result<UnixListener> {
    let path = dir.join(socket);
    // `sun_path`: 104 bytes on macOS, 108 on Linux, with its NUL.
    let limit = if cfg!(target_os = "macos") { 103 } else { 107 };
    let length = path.as_os_str().len();
    if length > limit {
        bail!(
            "the control socket's path is {length} bytes, over this system's {limit}: {}",
            path.display()
        );
    }
    if path.exists() {
        if UnixStream::connect(&path).is_ok() {
            bail!("another Noon runtime answers on {}", path.display());
        }
        std::fs::remove_file(&path).context("could not remove a stale control socket")?;
    }
    let listener = UnixListener::bind(&path).context("could not listen on the control socket")?;
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
    Ok(listener)
}

/// Serves clients from the socket: each request frame goes to `deliver`,
/// responses go out through the returned [`Clients`].
fn start(
    dir: &Path,
    deliver: impl Fn(Vec<u8>, Option<Peer>) -> bool + Send + Clone + 'static,
    invalid: impl Fn(String) -> bool + Send + Clone + 'static,
) -> Result<Arc<Clients>> {
    let listener = bind(dir, SOCKET)?;
    let terminal_listener = bind(dir, TERMINAL_SOCKET)?;
    let clients = Clients::new();
    start_terminal_listener(terminal_listener, Arc::clone(&clients), deliver.clone());
    let accepting = Arc::clone(&clients);
    let me = unsafe { libc::geteuid() };
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { continue };
            if peer_uid(&stream) != Some(me) {
                diag!("refused a connection from another user");
                continue;
            }
            let _ = stream.set_write_timeout(Some(WRITE_TIMEOUT));
            let Ok(reading) = stream.try_clone() else {
                continue;
            };
            let Some(generation) = accepting.admit(stream) else {
                continue;
            };
            diag!("client {generation} connected");
            let (deliver, invalid, clients) =
                (deliver.clone(), invalid.clone(), Arc::clone(&accepting));
            std::thread::spawn(move || {
                let mut reader = std::io::BufReader::new(reading);
                loop {
                    match crate::protocol::read_frame_limited(
                        &mut reader,
                        crate::protocol::REQUEST_FRAME,
                    ) {
                        Ok(Some(frame)) => {
                            if !deliver(frame, Some(Peer::Primary(generation))) {
                                break;
                            }
                        }
                        Ok(None) => break,
                        // An oversized or broken frame ends this client only.
                        Err(error) => {
                            let _ = invalid(format!("{error:#}"));
                            break;
                        }
                    }
                }
                clients.left_peer(Peer::Primary(generation));
                diag!("client {generation} disconnected");
            });
        }
    });
    Ok(clients)
}

fn start_terminal_listener(
    listener: UnixListener,
    clients: Arc<Clients>,
    deliver: impl Fn(Vec<u8>, Option<Peer>) -> bool + Send + Clone + 'static,
) {
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            if peer_uid(&stream) != Some(unsafe { libc::geteuid() }) {
                continue;
            }
            let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
            let _ = stream.set_write_timeout(Some(WRITE_TIMEOUT));
            let Ok(reading) = stream.try_clone() else {
                continue;
            };
            let mut reader = std::io::BufReader::new(reading);
            // The token is a frame on the pipe, never a shell argument.
            let request = crate::protocol::read_frame(&mut reader)
                .ok()
                .flatten()
                .and_then(|frame| serde_json::from_slice::<crate::protocol::Request>(&frame).ok());
            let Some(request) = request
                .filter(|r| r.method == "terminal.lane" && r.version == crate::protocol::VERSION)
            else {
                continue;
            };
            let Some(token) = request.params["token"].as_str() else {
                continue;
            };
            let _ = reader.get_ref().set_read_timeout(None);
            let Some(peer) = clients.admit_terminal(stream, token) else {
                continue;
            };
            let reply = crate::protocol::Response::new(
                request.id,
                Ok(serde_json::json!({"connected": true})),
            );
            if let Ok(mut line) = serde_json::to_vec(&reply) {
                line.push(b'\n');
                clients.send_to(Some(peer), &line);
            }
            let (deliver, clients) = (deliver.clone(), Arc::clone(&clients));
            std::thread::spawn(move || {
                while let Ok(Some(frame)) = crate::protocol::read_frame(&mut reader) {
                    if !deliver(frame, Some(peer)) {
                        break;
                    }
                }
                clients.left_peer(peer);
            });
        }
    });
}

pub fn terminal_method(method: &str) -> bool {
    matches!(method, "session.output" | "terminal.output") || terminal_control(method)
}

pub fn terminal_control(method: &str) -> bool {
    matches!(
        method,
        "session.input"
            | "session.resize"
            | "session.interrupt"
            | "terminal.input"
            | "terminal.resize"
    )
}

/// The runtime's client: stdin (the app's pipe; `closed` is set when it
/// ends), or with `listening` the control socket's clients. Each request
/// frame goes to `deliver`; an unreadable one to `invalid`.
pub fn clients(
    dir: &Path,
    listening: bool,
    closed: Arc<std::sync::atomic::AtomicBool>,
    deliver: impl Fn(Vec<u8>, Option<Peer>) -> bool + Send + Clone + 'static,
    invalid: impl Fn(String) -> bool + Send + Clone + 'static,
) -> Result<Option<Arc<Clients>>> {
    if listening {
        rotate(&dir.join("Logs/runtime.log"));
        return start(dir, deliver, invalid).map(Some);
    }
    std::thread::spawn(move || {
        let mut reader = std::io::BufReader::new(std::io::stdin());
        // The app's requests: up to 4 MiB (`frames_v2`); a larger frame ends
        // the connection before anything in it is acted on.
        while let Ok(Some(frame)) =
            crate::protocol::read_frame_limited(&mut reader, crate::protocol::REQUEST_FRAME)
        {
            if !deliver(frame, None) {
                break;
            }
        }
        closed.store(true, std::sync::atomic::Ordering::SeqCst);
    });
    Ok(None)
}

/// Writes each response as one line to the client: stdout, where a failed
/// write sets `broken` (the app is gone); or the socket's current client,
/// which a failed write only drops (a listening runtime outlives clients).
pub fn writer(
    clients: Option<Arc<Clients>>,
    output: std::sync::mpsc::Receiver<crate::protocol::Response>,
    broken: Arc<std::sync::atomic::AtomicBool>,
) -> std::thread::JoinHandle<()> {
    std::thread::spawn(move || {
        if let Some(clients) = clients {
            while let Ok(response) = output.recv() {
                if let Ok(mut line) = serde_json::to_vec(&response) {
                    line.push(b'\n');
                    clients.send_to(response.peer, &line);
                }
            }
            return;
        }
        let mut writer = std::io::stdout().lock();
        while let Ok(response) = output.recv() {
            if serde_json::to_writer(&mut writer, &response).is_err()
                || writeln!(writer).is_err()
                || writer.flush().is_err()
            {
                broken.store(true, std::sync::atomic::Ordering::SeqCst);
                break;
            }
        }
    })
}

/// `atlas-runtime attach --data-dir D [--start|--no-start]`: relays stdin to
/// the runtime's socket and its replies to stdout. Never takes the lock.
pub fn attach() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(2).collect();
    let mut dir = None;
    let mut start = true;
    let mut terminal = false;
    let mut words = args.iter();
    while let Some(word) = words.next() {
        match word.as_str() {
            "--data-dir" => dir = words.next().map(PathBuf::from),
            "--start" => start = true,
            "--no-start" => start = false,
            "--lane" if words.next().map(String::as_str) == Some("terminal") => terminal = true,
            other => bail!("attach: unknown argument {other}"),
        }
    }
    let Some(dir) = dir.filter(|d| d.is_absolute()) else {
        bail!("attach requires --data-dir with an absolute PATH");
    };
    let socket = dir.join(if terminal { TERMINAL_SOCKET } else { SOCKET });
    let stream = match UnixStream::connect(&socket) {
        Ok(stream) => stream,
        Err(_) if terminal || !start => std::process::exit(EXIT_NOT_RUNNING),
        Err(_) => match spawn_and_connect(&dir, &socket) {
            Ok(stream) => stream,
            Err(error) => {
                eprintln!("{error:#}");
                eprint!("{}", log_tail(&dir, 20));
                std::process::exit(EXIT_START_FAILED);
            }
        },
    };
    relay(stream)
}

/// Starts `serve --listen` detached (its own session, stdin from /dev/null,
/// output to its log) and waits up to 10 s for its socket. Two attaches
/// starting at once both spawn: the data folder's lock makes one runtime
/// exit, and both connect to the other.
fn spawn_and_connect(dir: &Path, socket: &Path) -> Result<UnixStream> {
    std::fs::create_dir_all(dir)?;
    std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
    let logs = dir.join("Logs");
    std::fs::create_dir_all(&logs)?;
    let log_path = logs.join("runtime.log");
    rotate(&log_path);
    let log = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&log_path)?;
    let mut command = std::process::Command::new(std::env::current_exe()?);
    command
        .arg("serve")
        .arg("--data-dir")
        .arg(dir)
        .arg("--listen")
        .current_dir("/")
        .stdin(std::process::Stdio::null())
        .stdout(log.try_clone()?)
        .stderr(log);
    unsafe {
        command.pre_exec(|| {
            if libc::setsid() < 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let mut child = command.spawn().context("could not start Noon's runtime")?;
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        if let Ok(stream) = UnixStream::connect(socket) {
            // Reaped by init once we exit; never waited for here.
            std::mem::forget(child);
            return Ok(stream);
        }
        if let Ok(Some(status)) = child.try_wait() {
            // Lost the race for the lock to another start: connect to that one.
            if let Ok(stream) = UnixStream::connect(socket) {
                return Ok(stream);
            }
            if Instant::now() >= deadline {
                bail!("Noon's runtime exited at start ({status})");
            }
        }
        if Instant::now() >= deadline {
            bail!("Noon's runtime didn't start listening within 10 seconds");
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// Bytes both ways until either side ends.
fn relay(stream: UnixStream) -> Result<()> {
    let mut to_runtime = stream.try_clone()?;
    let done = Arc::new(std::sync::atomic::AtomicBool::new(false));
    std::thread::spawn(move || {
        let mut input = std::io::stdin().lock();
        let mut buffer = [0u8; 64 * 1024];
        loop {
            match input.read(&mut buffer) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    if to_runtime.write_all(&buffer[..n]).is_err() {
                        break;
                    }
                }
            }
        }
        // The client's input ended: the runtime sees it leave.
        let _ = to_runtime.shutdown(std::net::Shutdown::Both);
    });
    let mut from_runtime = stream;
    let mut output = std::io::stdout().lock();
    let mut buffer = [0u8; 64 * 1024];
    loop {
        match from_runtime.read(&mut buffer) {
            Ok(0) | Err(_) => break,
            Ok(n) => {
                if output.write_all(&buffer[..n]).is_err() || output.flush().is_err() {
                    break;
                }
            }
        }
    }
    done.store(true, std::sync::atomic::Ordering::SeqCst);
    Ok(())
}

/// The log keeps under 4 MiB, with one previous copy.
pub fn rotate(path: &Path) {
    if std::fs::metadata(path).is_ok_and(|m| m.len() > 4 * 1024 * 1024) {
        let _ = std::fs::rename(path, path.with_extension("log.1"));
    }
}

/// The last `lines` lines of the runtime's log, for a failed start.
fn log_tail(dir: &Path, lines: usize) -> String {
    let text = tail(&dir.join("Logs/runtime.log"), 64 * 1024);
    let all: Vec<&str> = text.lines().collect();
    let mut out = all[all.len().saturating_sub(lines)..].join("\n");
    out.push('\n');
    out
}

/// The last `bytes` of a file, from a line start, lossy UTF-8.
pub fn tail(path: &Path, bytes: u64) -> String {
    use std::io::Seek;
    let Ok(mut file) = std::fs::File::open(path) else {
        return String::new();
    };
    let length = file.metadata().map(|m| m.len()).unwrap_or(0);
    let start = length.saturating_sub(bytes);
    if file.seek(std::io::SeekFrom::Start(start)).is_err() {
        return String::new();
    }
    let mut data = Vec::new();
    let _ = file.take(bytes).read_to_end(&mut data);
    if start > 0 {
        if let Some(newline) = data.iter().position(|b| *b == b'\n') {
            data.drain(..=newline);
        }
    }
    String::from_utf8_lossy(&data).into_owned()
}

/// `logs.tail {bytes}`: the end of the runtime's own log (at most 256 KiB).
pub fn logs_tail(dir: &Path, params: &serde_json::Value) -> serde_json::Value {
    let bytes = params["bytes"].as_u64().unwrap_or(65_536).min(262_144);
    serde_json::json!({"text": tail(&dir.join("Logs/runtime.log"), bytes)})
}

/// `hello.host`: what the client shows about the computer.
pub fn host() -> serde_json::Value {
    let mut name = [0u8; 256];
    let hostname =
        (unsafe { libc::gethostname(name.as_mut_ptr().cast(), name.len()) } == 0).then(|| {
            let end = name.iter().position(|b| *b == 0).unwrap_or(name.len());
            String::from_utf8_lossy(&name[..end]).into_owned()
        });
    serde_json::json!({
        "os": std::env::consts::OS,
        "arch": std::env::consts::ARCH,
        "hostname": hostname,
        "user": std::env::var("USER").ok().or_else(|| std::env::var("LOGNAME").ok()),
        "home": std::env::var("HOME").ok(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tail_starts_at_a_line() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("log");
        std::fs::write(&path, "first line\nsecond\nthird\n").unwrap();
        assert_eq!(tail(&path, 10), "third\n");
        assert_eq!(tail(&path, 1000), "first line\nsecond\nthird\n");
        assert_eq!(tail(&dir.path().join("missing"), 10), "");
    }

    #[test]
    fn a_stale_socket_is_replaced_and_a_live_one_refused() {
        let dir = tempfile::tempdir().unwrap();
        drop(UnixListener::bind(dir.path().join(SOCKET)).unwrap());
        // Another test's fork can hold the dropped listener until its exec.
        let gone = Instant::now() + Duration::from_secs(10);
        while UnixStream::connect(dir.path().join(SOCKET)).is_ok() {
            assert!(Instant::now() < gone, "the dropped listener still answers");
            std::thread::sleep(Duration::from_millis(10));
        }
        let live = bind(dir.path(), SOCKET).unwrap();
        assert!(bind(dir.path(), SOCKET).is_err());
        drop(live);
    }

    #[test]
    fn a_stalled_client_holds_only_its_own_writes() {
        let clients = Clients::new();
        let (stream, peer) = UnixStream::pair().unwrap();
        stream
            .set_write_timeout(Some(Duration::from_secs(20)))
            .unwrap();
        clients.admit(stream).unwrap();
        let stalled = Arc::clone(&clients.lock().primary.as_ref().unwrap().stream);
        let writing = Arc::clone(&clients);
        // More than the socket buffer, to a peer that never reads.
        let writer = std::thread::spawn(move || writing.send_to(None, &vec![b'x'; 8 << 20]));
        while stalled.try_lock().is_ok() {
            assert!(!writer.is_finished(), "the write didn't stall");
            std::thread::sleep(Duration::from_millis(5));
        }
        let asked = Instant::now();
        assert!(clients.absent_for().is_none());
        let (other, _other_peer) = UnixStream::pair().unwrap();
        clients.admit(other).unwrap();
        // Half the write's own limit: behind the write, it takes all of it.
        assert!(
            asked.elapsed() < Duration::from_secs(10) && !writer.is_finished(),
            "a new client waited for the write"
        );
        drop(peer);
        writer.join().unwrap();
    }

    #[test]
    fn a_socket_path_over_the_limit_is_named() {
        let dir = tempfile::tempdir().unwrap();
        let deep = dir.path().join("d".repeat(120));
        std::fs::create_dir(&deep).unwrap();
        let error = bind(&deep, SOCKET).unwrap_err().to_string();
        assert!(error.contains("bytes, over this system's"), "{error}");
    }

    #[test]
    fn an_ending_runtime_admits_nobody() {
        // Idle: refused only once nobody has been here for the whole time.
        let clients = Clients::new();
        let (first, _first_peer) = UnixStream::pair().unwrap();
        let one = clients.admit(first).unwrap();
        assert!(!clients.close_idle(Duration::ZERO), "a client is here");
        clients.left_peer(Peer::Primary(one));
        assert!(!clients.close_idle(Duration::from_secs(60)), "just left");
        let (second, _second_peer) = UnixStream::pair().unwrap();
        let two = clients.admit(second).unwrap();
        clients.left_peer(Peer::Primary(two));
        assert!(clients.close_idle(Duration::ZERO));
        let (late, mut late_peer) = UnixStream::pair().unwrap();
        assert!(clients.admit(late).is_none());
        assert_eq!(late_peer.read(&mut [0; 1]).unwrap(), 0, "its end is said");
        // `shutdown`: the client that asked stays for its reply.
        let clients = Clients::new();
        let (asking, mut asking_peer) = UnixStream::pair().unwrap();
        clients.admit(asking).unwrap();
        clients.close();
        let (late, _late_peer) = UnixStream::pair().unwrap();
        assert!(clients.admit(late).is_none());
        clients.send_to(None, b"stopped\n");
        let mut line = [0; 8];
        asking_peer.read_exact(&mut line).unwrap();
        assert_eq!(&line, b"stopped\n");
    }

    #[test]
    fn the_newest_client_wins() {
        let clients = Clients::new();
        let (first, mut first_peer) = UnixStream::pair().unwrap();
        let (second, mut second_peer) = UnixStream::pair().unwrap();
        let one = clients.admit(first).unwrap();
        assert!(clients.absent_for().is_none());
        clients.admit(second).unwrap();
        let mut seen = String::new();
        first_peer.read_to_string(&mut seen).unwrap();
        assert_eq!(seen, format!("{REPLACED}\n"));
        // The first client's reader ending doesn't drop the second.
        clients.left_peer(Peer::Primary(one));
        clients.send_to(None, b"hello\n");
        let mut line = [0u8; 6];
        second_peer.read_exact(&mut line).unwrap();
        assert_eq!(&line, b"hello\n");
        clients.left_peer(Peer::Primary(one + 1));
        assert!(clients.absent_for().is_some());
    }

    #[test]
    fn terminal_lane_belongs_to_the_current_primary_and_has_its_own_writes() {
        let clients = Clients::new();
        let (primary, _primary_peer) = UnixStream::pair().unwrap();
        let generation = clients.admit(primary).unwrap();
        let token = clients.terminal_token(generation).unwrap();
        let (unknown, _unknown_peer) = UnixStream::pair().unwrap();
        assert!(clients.admit_terminal(unknown, "wrong token").is_none());
        let (terminal, mut terminal_peer) = UnixStream::pair().unwrap();
        let lane = clients.admit_terminal(terminal, &token).unwrap();
        let (duplicate, _duplicate_peer) = UnixStream::pair().unwrap();
        assert!(clients.admit_terminal(duplicate, &token).is_none());
        clients.send_to(Some(lane), b"output\n");
        let mut line = [0; 7];
        terminal_peer.read_exact(&mut line).unwrap();
        assert_eq!(&line, b"output\n");

        let (replacement, _replacement_peer) = UnixStream::pair().unwrap();
        let next = clients.admit(replacement).unwrap();
        assert_eq!(terminal_peer.read(&mut [0]).unwrap(), 0);
        assert!(!clients.current(lane));
        assert!(clients.current(Peer::Primary(next)));
        assert!(clients.terminal_token(generation).is_none());
        let (late, _late_peer) = UnixStream::pair().unwrap();
        assert!(clients.admit_terminal(late, &token).is_none());
        clients.left_peer(lane);
        assert!(clients.current(Peer::Primary(next)));
    }

    #[test]
    fn admitted_terminal_requests_survive_eof_until_the_primary_fallback() {
        let clients = Clients::new();
        let (primary, _primary_peer) = UnixStream::pair().unwrap();
        let primary = clients.admit(primary).unwrap();
        let (terminal, _terminal_peer) = UnixStream::pair().unwrap();
        let lane = clients
            .admit_terminal(terminal, &clients.terminal_token(primary).unwrap())
            .unwrap();
        let Peer::Terminal(epoch) = lane else {
            unreachable!()
        };
        clients.left_peer(lane);
        assert!(!clients.current(lane), "the reply socket is gone");
        assert!(
            clients.accepts_terminal_requests(epoch),
            "queued requests still belong to the primary"
        );
        assert!(clients.fence_terminal(primary));
        assert!(
            !clients.accepts_terminal_requests(epoch),
            "fallback retires the previous channel"
        );
        assert!(clients.current(Peer::Primary(primary)));
    }
}
