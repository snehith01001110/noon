//! How a supervisor ends without a Stop: its runtime is gone, a signal asked it to go,
//! or it failed. What the agent started ends with it, as at Stop.
use super::{reap_undeliverable, signal_owned, ChildState};
use crate::stop_tree::Looker;
use std::{
    fs::File,
    os::fd::AsRawFd,
    sync::{
        atomic::{AtomicBool, AtomicI32, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};

/// Between the agent's SIGTERM and its SIGKILL, and the same for what it started.
pub(super) const GRACE: Duration = Duration::from_millis(750);

/// The running agent, for whoever ends it when the main loop may be blocked.
#[derive(Clone)]
pub(super) struct Watched {
    pub(super) pid: i32,
    pub(super) terminal: Arc<File>,
    pub(super) state: Arc<Mutex<ChildState>>,
    pub(super) looker: Arc<Looker>,
}

impl Watched {
    fn is_gone(&self) -> bool {
        let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        state.exit_code.is_some() || super::is_dead(self.pid).unwrap_or(false)
    }
    /// Independent of stdout: backpressure must not defeat parent-death cleanup.
    pub(super) fn end(&self) {
        // Gone by itself, with no Stop begun: what it started stays, as ever.
        if !self.looker.is_stopping() && self.is_gone() {
            let _ = reap_undeliverable(self.pid, &self.terminal, &self.state);
            return;
        }
        self.looker.stopping(self.pid);
        signal_owned(
            self.pid,
            self.terminal.as_raw_fd(),
            &self.state,
            libc::SIGTERM,
        );
        std::thread::sleep(GRACE);
        // Reap independently of stdout: a dead but unreaped leader would remain
        // while the main thread is blocked delivering output to a missing parent.
        let reaped = reap_undeliverable(self.pid, &self.terminal, &self.state);
        self.looker.end(GRACE);
        if reaped.is_err() {
            // Delivery is impossible and bounded exact-child cleanup failed.
            // Exit this supervisor to release all PTY descriptors, including
            // reader/writer threads blocked behind undeliverable queues.
            crate::private_tmp::exit(1);
        }
    }
}

/// The main loop's: dropped while the agent runs or a Stop is unfinished (an event that
/// couldn't be sent, a failure), it ends the agent and what it started.
pub(super) struct Unfinished {
    pub(super) agent: Watched,
    pub(super) finished: bool,
}

impl Drop for Unfinished {
    fn drop(&mut self) {
        if !self.finished {
            self.agent.end();
        }
    }
}

/// Whether a signal arrived.
static CAME: AtomicBool = AtomicBool::new(false);
pub(super) fn signal_came() -> bool {
    CAME.load(Ordering::SeqCst)
}
/// Where a signal's handler writes, for the thread that acts on it.
static ASKED: AtomicI32 = AtomicI32::new(-1);

extern "C" fn asked(_: libc::c_int) {
    // Only what a handler may do: a flag and one write, the interrupted call's errno
    // put back.
    CAME.store(true, Ordering::SeqCst);
    unsafe {
        let errno = errno();
        let saved = *errno;
        libc::write(ASKED.load(Ordering::Relaxed), [0u8].as_ptr().cast(), 1);
        *errno = saved;
    }
}

unsafe fn errno() -> *mut libc::c_int {
    #[cfg(target_os = "macos")]
    return libc::__error();
    #[cfg(not(target_os = "macos"))]
    libc::__errno_location()
}

/// Calls `go` once, on a thread of its own, when SIGTERM, SIGHUP or SIGINT first
/// arrives, instead of ending at once. One that is ignored (`nohup`) stays so; programs
/// started from here get the defaults back when they are run.
pub(super) fn on_signal(go: impl FnOnce() + Send + 'static) {
    use std::io::Read;
    let Ok((mut reader, writer)) = std::io::pipe() else {
        return; // A signal then ends the supervisor at once.
    };
    let started = std::thread::Builder::new()
        .name("supervisor-signal".into())
        .spawn(move || {
            if reader.read_exact(&mut [0u8; 1]).is_ok() {
                go();
            }
        });
    if started.is_err() {
        return;
    }
    // Never blocks a handler, and never closed.
    unsafe { libc::fcntl(writer.as_raw_fd(), libc::F_SETFL, libc::O_NONBLOCK) };
    ASKED.store(
        std::os::fd::IntoRawFd::into_raw_fd(writer),
        Ordering::Relaxed,
    );
    for signal in [libc::SIGTERM, libc::SIGHUP, libc::SIGINT] {
        unsafe {
            let mut now: libc::sigaction = std::mem::zeroed();
            if libc::sigaction(signal, std::ptr::null(), &mut now) != 0
                || now.sa_sigaction == libc::SIG_IGN
            {
                continue;
            }
            let mut ours: libc::sigaction = std::mem::zeroed();
            ours.sa_sigaction = asked as extern "C" fn(libc::c_int) as usize;
            ours.sa_flags = libc::SA_RESTART;
            libc::sigemptyset(&mut ours.sa_mask);
            libc::sigaction(signal, &ours, std::ptr::null_mut());
        }
    }
}

/// After a signal, how long the main loop has to end the agent and say so before it is
/// done without it (its events may wait on a runtime that doesn't read them).
const PATIENCE: Duration = Duration::from_secs(3);

/// What a signal does: the main loop, or the start before it, ends as when the runtime
/// is gone (`ending`); one that can't is ended from here.
pub(super) fn signalled(
    ending: &AtomicBool,
    agent: &Mutex<Option<Watched>>,
    wake: &super::terminal::Wake,
) {
    {
        let _agent = agent.lock().unwrap_or_else(|e| e.into_inner());
        ending.store(true, Ordering::SeqCst);
    }
    wake.wake();
    std::thread::sleep(PATIENCE);
    // Whoever else is ending it may not be done: this waits for that, and then has
    // nothing left to do.
    let agent = agent.lock().unwrap_or_else(|e| e.into_inner()).clone();
    if let Some(agent) = agent {
        agent.end();
    }
    crate::private_tmp::exit(1);
}
