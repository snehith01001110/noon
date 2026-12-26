//! A task's process as the runtime holds it: first its workspace's creator, then its
//! supervisor. And who goes first (#187): a task whose workspace is ready launches before
//! the next checkout in the same repository starts. Both need the repository's operation
//! lock, which nobody queues for, so the creators still waiting are told to hold.
use super::{Control, Server};
use std::{
    io::Write,
    path::Path,
    process::{Child, ChildStdin},
    sync::mpsc,
    time::{Duration, Instant},
};

/// What a waiting creator is told on its stdin.
pub const HOLD: &str = "hold\n";
const GO: &str = "go\n";

pub(super) struct Runner {
    pub(super) child: Child,
    pub(super) input: Option<mpsc::SyncSender<Control>>,
    /// The workspace creator's stdin: told to hold while a ready task launches.
    pub(super) worker: Option<ChildStdin>,
    /// The last thing it was told: whether to hold.
    pub(super) held: bool,
    pub(super) preparing: bool,
    /// SK2b: the workspace creator holds the project's lock (its checkout
    /// runs); until then it waits its turn, under the queue's limit.
    pub(super) locked: bool,
    /// SK2b: the creator found the lock held by other work and waits for it.
    pub(super) waiting: bool,
    /// The supervisor's generation; 0 while the workspace is being created.
    pub(super) generation: u64,
    pub(super) resumes: u32,
    pub(super) since: Instant,
    pub(super) repository_identity: crate::repository_identity::Repository,
    pub(super) owner_intent: iso_code::restricted::OwnerIntent,
}
impl Drop for Runner {
    fn drop(&mut self) {
        if self.preparing {
            // Unreaped worker in its own process group; no persisted PID is used.
            unsafe {
                libc::kill(-(self.child.id() as i32), libc::SIGKILL);
            }
        } else {
            // Closing the control pipe tells the independent PTY owner to terminate its child.
            self.input.take();
        }
        // PTY supervisors have a 750ms escalation and bounded output drain.
        let deadline = Instant::now() + Duration::from_secs(3);
        loop {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                break;
            }
            if Instant::now() >= deadline {
                let _ = self.child.kill();
                let _ = self.child.wait();
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}

impl Server {
    /// Whether a task of the repository whose Git folder is `common` checks out or is
    /// about to launch: a checkout that hasn't started waits for it.
    pub(super) fn launches_first(&self, common: &Path) -> bool {
        self.runners.iter().any(|(id, runner)| {
            runner.repository_identity.common() == common && self.start_times.launches_next(id)
        })
    }
    /// Tells each waiting creator when that changes. Called on every turn of the loop.
    pub(super) fn order_checkouts(&mut self) {
        let changed: Vec<String> = self
            .runners
            .iter()
            .filter(|(_, r)| r.preparing && !r.locked && r.worker.is_some())
            .filter(|(_, r)| r.held != self.launches_first(r.repository_identity.common()))
            .map(|(id, _)| id.clone())
            .collect();
        for id in changed {
            if let Some(runner) = self.runners.get_mut(&id) {
                runner.held = !runner.held;
                let word = if runner.held { HOLD } else { GO };
                // A creator that is gone is reported by its own output's end.
                if let Some(worker) = &mut runner.worker {
                    let _ = worker.write_all(word.as_bytes());
                }
            }
        }
    }
}
