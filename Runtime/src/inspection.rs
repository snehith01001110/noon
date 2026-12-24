//! Ownership of admitted jobs and their transient Git processes.
//! Cancellation never uses persisted PIDs or reaches terminal/merge owners.
use anyhow::{bail, Result};
use std::{
    cell::RefCell,
    io,
    os::unix::process::CommandExt,
    process::{Child, ChildStderr, ChildStdin, ChildStdout, Command, ExitStatus},
    sync::{Arc, Condvar, Mutex},
    thread::JoinHandle,
};

#[derive(Default)]
struct State {
    cancelled: bool,
    commands: usize,
}
#[derive(Default)]
struct Owner {
    state: Mutex<State>,
    drained: Condvar,
}
impl Owner {
    fn cancel(&self) {
        self.state
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .cancelled = true;
    }
    fn cancelled(&self) -> bool {
        self.state
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .cancelled
    }
    fn drain(&self) {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        while state.commands != 0 {
            state = self.drained.wait(state).unwrap_or_else(|p| p.into_inner());
        }
    }
    fn admit(self: &Arc<Self>) -> Result<Permit> {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        if state.cancelled {
            bail!("Repository inspection cancelled during runtime shutdown");
        }
        state.commands += 1;
        Ok(Permit(Arc::clone(self)))
    }
}
struct Permit(Arc<Owner>);
impl Drop for Permit {
    fn drop(&mut self) {
        let mut state = self.0.state.lock().unwrap_or_else(|p| p.into_inner());
        state.commands -= 1;
        self.0.drained.notify_all();
    }
}
thread_local! {
    static CURRENT: RefCell<Option<Arc<Owner>>> = const { RefCell::new(None) };
}
struct Scope(Option<Arc<Owner>>);
impl Drop for Scope {
    fn drop(&mut self) {
        CURRENT.with(|current| *current.borrow_mut() = self.0.take());
    }
}
fn scoped<T>(owner: Arc<Owner>, operation: impl FnOnce() -> T) -> T {
    let previous = CURRENT.with(|current| current.borrow_mut().replace(owner));
    let _scope = Scope(previous);
    operation()
}

pub struct Job {
    owner: Arc<Owner>,
    thread: Option<JoinHandle<()>>,
}
impl Job {
    pub fn spawn(operation: impl FnOnce() + Send + 'static) -> io::Result<Self> {
        let owner = Arc::new(Owner::default());
        let worker = Arc::clone(&owner);
        let thread = std::thread::Builder::new()
            .name("atlas-inspection".into())
            .spawn(move || scoped(worker, operation))?;
        Ok(Self {
            owner,
            thread: Some(thread),
        })
    }
    pub fn cancel(&self) {
        self.owner.cancel();
    }
    pub fn drain_commands(&self) {
        self.owner.drain();
    }
    pub fn finish(mut self) {
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}
impl Drop for Job {
    fn drop(&mut self) {
        self.cancel();
        self.drain_commands();
        // A job may be waiting to send a reply or doing filesystem-only work.
        // Its cancelled scope cannot admit another child; don't join a blocked
        // sender while the shutdown thread owns its message receiver.
        if self.thread.as_ref().is_some_and(|t| t.is_finished()) {
            if let Some(thread) = self.thread.take() {
                let _ = thread.join();
            }
        }
    }
}

/// SK2a review: a long-lived thread's Git commands, ended at once when it is
/// told to stop. A task's Git status sampler runs in one, so a slow `git
/// status` (seconds on a large worktree) never outlasts its supervisor's exit
/// budget, nor runs on in its own process group after it.
#[derive(Clone, Default)]
pub struct Cancellable(Arc<Owner>);
impl Cancellable {
    /// Commands running in `operation` (on this thread) end when `cancel` is
    /// called; later ones aren't started.
    pub fn run<T>(&self, operation: impl FnOnce() -> T) -> T {
        scoped(Arc::clone(&self.0), operation)
    }
    pub fn cancel(&self) {
        self.0.cancel();
    }
    /// `cancel`, then waits at most `limit` for the running commands to have
    /// ended: for a thread nobody joins, whose process may exit right after.
    pub fn end(&self, limit: std::time::Duration) {
        self.cancel();
        let state = self.0.state.lock().unwrap_or_else(|p| p.into_inner());
        let _ = self
            .0
            .drained
            .wait_timeout_while(state, limit, |state| state.commands != 0);
    }
}

/// Retained metadata operations finish before runtime ownership is released.
/// The permit ends before the caller sends a reply, so backpressure cannot
/// prevent shutdown from draining the operation. No terminal or merge owner
/// participates in this scope.
pub fn retained_operation<T>(operation: impl FnOnce() -> Result<T>) -> Result<T> {
    let _permit = CURRENT.with(|current| {
        let current = current.borrow();
        let owner = current
            .as_ref()
            .ok_or_else(|| anyhow::anyhow!("Retained operation requires an owned job"))?;
        owner.admit()
    })?;
    check_cancelled()?;
    operation()
}

pub fn check_cancelled() -> Result<()> {
    if CURRENT.with(|current| current.borrow().as_ref().is_some_and(|o| o.cancelled())) {
        bail!("Repository operation cancelled during runtime shutdown; artifacts retained");
    }
    Ok(())
}

/// The permit spans spawn, process reaping and pipe drain, including unwinding.
/// Cancellation polls never signal a PID once this guard has reaped its child.
/// Set only in the analysis worker, which is itself the leader of a process group the
/// runtime kills as a whole: its Git children then stay in that group, so they die
/// with it instead of outliving it in groups of their own.
static SHARE_CALLER_GROUP: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

pub fn share_caller_group() {
    SHARE_CALLER_GROUP.store(true, std::sync::atomic::Ordering::SeqCst);
}

fn shares_caller_group() -> bool {
    SHARE_CALLER_GROUP.load(std::sync::atomic::Ordering::SeqCst)
}

pub struct CommandChild {
    child: Child,
    reaped: bool,
    permit: Option<Permit>,
}
impl CommandChild {
    pub fn spawn(command: &mut Command) -> Result<Self> {
        let permit = CURRENT.with(|current| {
            current
                .borrow()
                .as_ref()
                .map(|owner| owner.admit())
                .transpose()
        })?;
        if !shares_caller_group() {
            command.process_group(0);
        }
        let child = command.spawn()?;
        Ok(Self {
            child,
            reaped: false,
            permit,
        })
    }
    pub fn cancelled(&self) -> bool {
        self.permit.as_ref().is_some_and(|p| p.0.cancelled())
    }
    pub fn take_stdin(&mut self) -> Option<ChildStdin> {
        self.child.stdin.take()
    }
    pub fn take_stdout(&mut self) -> Option<ChildStdout> {
        self.child.stdout.take()
    }
    pub fn take_stderr(&mut self) -> Option<ChildStderr> {
        self.child.stderr.take()
    }
    pub fn try_wait(&mut self) -> io::Result<Option<ExitStatus>> {
        let result = self.child.try_wait();
        if matches!(result, Ok(Some(_)))
            || result
                .as_ref()
                .err()
                .is_some_and(|e| e.raw_os_error() == Some(libc::ECHILD))
        {
            self.reaped = true;
        }
        result
    }
    /// Observe the leader's exit without reaping it so its group stays owned
    /// while we terminate any descendants that still hold its pipes.
    pub fn try_wait_and_clean_group(&mut self) -> io::Result<Option<ExitStatus>> {
        let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
        let result = unsafe {
            libc::waitid(
                libc::P_PID,
                self.child.id(),
                &mut info,
                libc::WEXITED | libc::WNOHANG | libc::WNOWAIT,
            )
        };
        if result != 0 {
            let error = io::Error::last_os_error();
            self.reaped = error.raw_os_error() == Some(libc::ECHILD);
            return Err(error);
        }
        if unsafe { info.si_pid() } == 0 {
            return Ok(None);
        }
        self.kill_and_wait().map(Some)
    }
    pub fn terminate(&mut self) {
        if !self.reaped {
            let _ = self.kill_and_wait();
        }
    }
    fn kill_and_wait(&mut self) -> io::Result<ExitStatus> {
        unsafe {
            let pid = self.child.id() as i32;
            libc::kill(
                if shares_caller_group() { pid } else { -pid },
                libc::SIGKILL,
            );
        }
        let result = self.child.wait();
        self.reaped = result.is_ok()
            || result
                .as_ref()
                .err()
                .is_some_and(|e| e.raw_os_error() == Some(libc::ECHILD));
        result
    }
}
impl Drop for CommandChild {
    fn drop(&mut self) {
        self.terminate();
        // The permit field drops only after the owned child has been reaped.
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    #[test]
    fn scope_unwind_reaps_its_child_before_commands_drain() {
        let owner = Arc::new(Owner::default());
        let mut pid = 0;
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            scoped(Arc::clone(&owner), || {
                let mut command = Command::new("/bin/sleep");
                command.arg("90");
                let child = CommandChild::spawn(&mut command).unwrap();
                pid = child.child.id() as i32;
                panic!("private fixture exits its inspection unexpectedly");
            });
        }));
        assert!(result.is_err());
        owner.cancel();
        owner.drain();
        assert!(pid > 0);
        assert_eq!(unsafe { libc::kill(pid, 0) }, -1);
        assert_eq!(io::Error::last_os_error().raw_os_error(), Some(libc::ESRCH));
    }

    #[test]
    fn cancelled_idle_job_cannot_later_spawn_a_command() {
        let fixture = tempfile::tempdir().unwrap();
        let marker = fixture.path().join("unexpected-command");
        let target = marker.clone();
        let (ready, admitted) = mpsc::channel();
        let (release, pending) = mpsc::channel();
        let job = Job::spawn(move || {
            ready.send(()).unwrap();
            pending.recv().unwrap();
            let mut command = Command::new("/usr/bin/touch");
            command.arg(target);
            assert!(CommandChild::spawn(&mut command).is_err());
        })
        .unwrap();
        admitted.recv().unwrap();
        job.cancel();
        job.drain_commands();
        release.send(()).unwrap();
        job.finish();
        assert!(!marker.exists());
    }
}
