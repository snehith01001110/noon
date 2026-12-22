//! Supervisor reports that change no session record: Stop's counts (PL22) and a message
//! between two tasks' agents (MG10, `crate::messages`).

use super::Server;
use crate::supervisor::Event;

impl Server {
    /// Whether `event` was one of them.
    pub(super) fn beside_the_record(&mut self, id: &str, event: &Event) -> bool {
        match event {
            // PL22: the supervisor's count of commands, and what a Stop couldn't end.
            Event::Commands { count } => {
                if *count == 0 {
                    self.stop_commands.remove(id);
                } else {
                    self.stop_commands.insert(id.to_owned(), *count);
                }
                true
            }
            Event::LeftAfterStop { names } => {
                diag!("Stop left running for {id}: {}", names.join(", "));
                self.left_after_stop.insert(id.to_owned(), names.clone());
                true
            }
            Event::Exited { .. } => {
                self.stop_commands.remove(id);
                false
            }
            Event::Message { from } => {
                let task = self.task_of_process(*from).filter(|task| task != id);
                if let Some(sender) = task {
                    let now = crate::protocol::now();
                    if let Err(error) = crate::messages::record(&self.db.0, &sender, id, now) {
                        diag!("a message from {sender} to {id} wasn't recorded: {error:#}");
                    }
                }
                true
            }
            _ => false,
        }
    }

    /// The task in whose terminal a process runs: the terminal's first process (its
    /// session's leader) was started by the task's supervisor.
    fn task_of_process(&self, pid: u32) -> Option<String> {
        let leader = unsafe { libc::getsid(i32::try_from(pid).ok()?) };
        let supervisor = crate::platform::parent_of(leader)?;
        let runner = |(_, r): &(&String, &super::Runner)| r.child.id() as i32 == supervisor;
        self.runners.iter().find(runner).map(|(id, _)| id.clone())
    }
}
