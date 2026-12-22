//! A hook command that always ends in time, whatever the disk does.
//!
//! Claude Code and Codex wait for `claude-event` and `codex-event`, and stop
//! one after 2 s with an error in the user's terminal. Both read Noon's data
//! folder, the workspace and the agent's settings: on a network home folder one
//! such read can take seconds, and nothing inside a process can end a read
//! that doesn't return. So the hook's work runs in a forked child, and this
//! process, which reads no file, waits for it, prints its answer and exits.
//!
//! Past the limit the child is killed, so it doesn't report an event late,
//! after the ones that followed it. (An agent that stops the hook itself stops
//! its whole process group: Claude Code 2.1.354, Codex 0.160.0 to 0.169.0.)
//! What it hadn't said stays untold, for a later hook to say.
use crate::agents::hooks::{self, Context, Reply, Told};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{PipeReader, PipeWriter, Read as _, Write as _};
use std::os::fd::AsRawFd as _;
use std::os::unix::net::UnixDatagram;
use std::path::PathBuf;
use std::time::{Duration, Instant};

/// The longest the whole hook waits for its work, from `run`. The agents' own
/// limit is 2 s and counts the shell and the loading of this program too, which
/// nothing here can bound; printing the answer and keeping what it told
/// (`told.json`'s lock, the advice packets) can take 300 ms of the rest.
const TOTAL: Duration = Duration::from_millis(1_500);
/// The longest an answer is kept: a told list is at most 256 KiB.
const ANSWER_BYTES: usize = 1024 * 1024;
/// Written once the hook's events are sent: JSON skips it before the answer.
const EVENTS_SENT: &[u8] = b"\n";

/// What the hook's work found to say: this process prints `output`, and only
/// then keeps what it told and records it (AC2 review).
#[derive(Serialize, Deserialize)]
pub struct Answer {
    output: String,
    folder: PathBuf,
    told: Told,
    now: i64,
    endpoint: String,
    /// The `advice` datagrams, as sent.
    packets: Vec<String>,
}

impl Answer {
    pub fn new(context: &Context, reply: Reply, endpoint: &str, packets: Vec<String>) -> Answer {
        Answer {
            output: reply.output,
            folder: context.folder.clone(),
            told: reply.told,
            now: reply.now,
            endpoint: endpoint.to_owned(),
            packets,
        }
    }

    fn deliver(mut self) {
        let mut out = std::io::stdout().lock();
        if writeln!(out, "{}", self.output)
            .and_then(|_| out.flush())
            .is_err()
        {
            return;
        }
        hooks::write_told(&self.folder, &mut self.told, self.now);
        let _ = self.record();
    }

    fn record(&self) -> std::io::Result<()> {
        let socket = UnixDatagram::unbound()?;
        socket.connect(&self.endpoint)?;
        let deadline = Instant::now() + Duration::from_millis(100);
        socket.set_write_timeout(Some(Duration::from_millis(50)))?;
        for packet in &self.packets {
            if !crate::provider::send_by(deadline, || socket.send(packet.as_bytes()))? {
                break;
            }
        }
        Ok(())
    }
}

/// How the hook's work says that its events are sent.
pub struct Progress(Option<PipeWriter>);

impl Progress {
    /// From here the work only looks for something to say, and the agent waits
    /// for that no longer than `hooks::DEADLINE`.
    pub fn events_sent(&mut self) {
        if let Some(pipe) = &mut self.0 {
            let _ = pipe.write_all(EVENTS_SENT);
        }
        test_stall("answer");
    }
}

/// Runs a hook command's `work` within the limits above. Never fails: the
/// observer can't block, approve or deny anything. Call it before the process
/// starts any thread (the child goes on after `fork` without `exec`).
pub fn run(work: impl FnOnce(&mut Progress) -> Result<Option<Answer>>) {
    let started = Instant::now();
    let parts = std::io::pipe().and_then(|pipe| {
        let null = File::options().write(true).open("/dev/null")?;
        Ok((pipe, null))
    });
    let forked = parts.map(|parts| (parts, unsafe { libc::fork() }));
    let ((reader, writer), null, child) = match forked {
        Ok(((pipe, null), child)) if child >= 0 => (pipe, null, child),
        // No descriptor or process to be had: unbounded, but the event is reported.
        _ => {
            if let Ok(Some(answer)) = work(&mut Progress(None)) {
                answer.deliver();
            }
            return;
        }
    };
    if child == 0 {
        drop(reader);
        in_child(work, writer, &null);
    }
    drop(writer);
    match read_by(reader, started) {
        Some(bytes) => {
            if let Ok(answer) = serde_json::from_slice::<Answer>(&bytes) {
                answer.deliver();
            }
            reap(child);
        }
        None => unsafe {
            // It ends when its read returns, at the latest; it isn't waited for.
            libc::kill(child, libc::SIGKILL);
        },
    }
}

/// The work, in the child: only its answer leaves it. The agent's pipes are
/// let go first, or an agent would wait for a child left behind.
fn in_child(
    work: impl FnOnce(&mut Progress) -> Result<Option<Answer>>,
    writer: PipeWriter,
    null: &File,
) -> ! {
    let silent = [libc::STDOUT_FILENO, libc::STDERR_FILENO]
        .iter()
        .all(|fd| unsafe { libc::dup2(null.as_raw_fd(), *fd) } >= 0);
    if silent {
        let mut progress = Progress(Some(writer));
        let answer = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            test_stall("events");
            work(&mut progress)
        }));
        if let (Ok(Ok(Some(answer))), Some(mut pipe)) = (answer, progress.0) {
            if let Ok(bytes) = serde_json::to_vec(&answer) {
                let _ = pipe.write_all(&bytes);
            }
        }
    }
    unsafe { libc::_exit(0) }
}

/// All the child wrote, once it closed its end; `None` past the limit.
fn read_by(mut reader: PipeReader, started: Instant) -> Option<Vec<u8>> {
    let mut deadline = started + TOTAL;
    let mut bytes = Vec::new();
    let mut chunk = vec![0; 64 * 1024];
    loop {
        let left = deadline.checked_duration_since(Instant::now())?;
        let mut ready = libc::pollfd {
            fd: reader.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        // Rounded up, so the last wait isn't a spin of zero-length ones.
        let wait = left.as_millis() as libc::c_int + 1;
        if unsafe { libc::poll(&mut ready, 1, wait) } <= 0 {
            // The limit, or a signal: the clock decides.
            continue;
        }
        let read = match reader.read(&mut chunk) {
            Ok(0) => return Some(bytes),
            Ok(read) => read,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => return None,
        };
        if bytes.is_empty() {
            deadline = deadline.min(Instant::now() + hooks::DEADLINE);
        }
        bytes.extend_from_slice(&chunk[..read]);
        if bytes.len() > ANSWER_BYTES {
            return None;
        }
    }
}

/// Collects a child that is done. Briefly: leaving a file on a stalled disk can
/// hold even an exit, and then the system collects it.
fn reap(child: libc::pid_t) {
    let until = Instant::now() + Duration::from_millis(50);
    while unsafe { libc::waitpid(child, std::ptr::null_mut(), libc::WNOHANG) } == 0
        && Instant::now() < until
    {
        std::thread::sleep(Duration::from_micros(200));
    }
}

/// Debug builds: a read that doesn't return, before the hook's events
/// (`ATLAS_TEST_HOOK_STALL=events`) or after them (`answer`).
fn test_stall(at: &str) {
    if cfg!(debug_assertions) && std::env::var("ATLAS_TEST_HOOK_STALL").as_deref() == Ok(at) {
        std::thread::sleep(Duration::from_secs(4));
    }
}
