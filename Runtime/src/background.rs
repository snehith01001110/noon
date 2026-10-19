//! Commands an agent left running when its turn ended, from its process tree, for
//! agents whose hooks don't list them (Codex; Claude's Stop does).
//!
//! Codex starts each command in a session of its own (with its own terminal when it
//! asks for one), and its MCP servers in process groups of their own, while its
//! helpers (its own `git`) stay in the agent's group. So the walk follows the
//! agent's process group, and each child it finds in another session is a command
//! left running. Not seen: a command that detached from the tree (`nohup … &` from
//! a finished shell, a daemon), and anything an MCP server starts.

use std::{
    collections::{BTreeMap, BTreeSet},
    time::Duration,
};

/// How long a command must have run to count: a hook process still exiting as the
/// turn ends is not work left running.
pub const SETTLED: Duration = Duration::from_secs(1);
/// How often a turn held for its commands checks whether they ended.
pub const SAMPLE: Duration = Duration::from_millis(500);
/// Bounds one walk of the agent's tree.
const PROCESS_LIMIT: usize = 4096;

/// A command left running: its session, and when its first process found started
/// (microseconds since the epoch), so a reused session ID is another command.
pub type Command = (i32, u64);

/// The commands (one per session) the agent left running that have run for at
/// least `settled`.
pub fn commands(agent: i32, settled: Duration) -> BTreeSet<Command> {
    let session = unsafe { libc::getsid(agent) };
    let group = unsafe { libc::getpgid(agent) };
    if session <= 0 || group <= 0 {
        return BTreeSet::new();
    }
    let mut sessions = BTreeMap::new();
    let mut walk = vec![agent];
    let mut visited = 0;
    'walk: while let Some(parent) = walk.pop() {
        for child in children(parent) {
            visited += 1;
            if visited > PROCESS_LIMIT {
                break 'walk;
            }
            // Zombies and processes gone since the listing are skipped.
            let Some(started) = crate::merge::process_started(child as u32) else {
                continue;
            };
            let (child_session, child_group) =
                unsafe { (libc::getsid(child), libc::getpgid(child)) };
            if child_session <= 0 {
                continue;
            }
            if child_session != session {
                let first = sessions.entry(child_session).or_insert(started);
                *first = (*first).min(started);
            } else if child_group == group {
                walk.push(child);
            }
        }
    }
    let now = crate::merge::now_micros();
    let settled = u64::try_from(settled.as_micros()).unwrap_or(u64::MAX);
    sessions
        .into_iter()
        .filter(|(_, started)| now.saturating_sub(*started) >= settled)
        .collect()
}

fn children(parent: i32) -> Vec<i32> {
    let mut pids = vec![0i32; 64];
    loop {
        let bytes = (pids.len() * std::mem::size_of::<i32>()) as libc::c_int;
        // The number of PIDs written, or less than one on failure.
        let count = unsafe { libc::proc_listchildpids(parent, pids.as_mut_ptr().cast(), bytes) };
        let Ok(count) = usize::try_from(count) else {
            return Vec::new();
        };
        if count < pids.len() || pids.len() >= PROCESS_LIMIT {
            pids.truncate(count.min(pids.len()));
            pids.retain(|pid| *pid > 0);
            return pids;
        }
        pids.resize(pids.len() * 2, 0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        os::unix::process::CommandExt,
        process::{Child, Command},
        time::Instant,
    };

    /// An agent like the one the supervisor spawns: the leader of its own session.
    fn agent(script: &str) -> Child {
        let mut command = Command::new("/bin/sh");
        command.args(["-c", script]);
        unsafe {
            command.pre_exec(|| {
                libc::setsid();
                Ok(())
            });
        }
        command.spawn().unwrap()
    }

    fn wait_for(agent: &Child, settled: Duration, expected: usize) -> usize {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            let found = commands(agent.id() as i32, settled).len();
            if found == expected || Instant::now() >= deadline {
                return found;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    fn stop(mut agent: Child) {
        unsafe {
            libc::kill(-(agent.id() as i32), libc::SIGKILL);
        }
        agent.kill().ok();
        agent.wait().ok();
    }

    #[test]
    fn children_lists_exactly_the_live_children() {
        let shell = agent("sleep 5 & sleep 5 & sleep 5 & wait");
        let deadline = Instant::now() + Duration::from_secs(5);
        while children(shell.id() as i32).len() < 3 && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(children(shell.id() as i32).len(), 3);
        // libproc returns how many PIDs it wrote, not bytes.
        let mut pids = [0i32; 8];
        let written =
            unsafe { libc::proc_listchildpids(shell.id() as i32, pids.as_mut_ptr().cast(), 32) };
        assert_eq!(written, 3);
        assert!(children(-1).is_empty());
        stop(shell);
    }

    #[test]
    fn commands_in_their_own_session_count_and_helpers_do_not() {
        // A helper in the agent's group (Codex's git), and one in a group of its
        // own (an MCP server) with a detached child (a browser it opens): none
        // counts. The second helper leaves the agent's group, so it ends by itself.
        let helpers = agent(
            "sleep 5 & \
             /usr/bin/perl -e 'setpgrp(0,0); \
               if (!fork) { require POSIX; POSIX::setsid(); sleep 3; exit } sleep 3' & \
             wait",
        );
        std::thread::sleep(Duration::from_millis(300));
        assert!(commands(helpers.id() as i32, Duration::ZERO).is_empty());
        stop(helpers);

        // Two commands with sessions of their own, one with a child of its own:
        // two commands. A process that just started doesn't count yet.
        let agent = agent(
            "/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); system(\"sleep 3\")' & \
             /usr/bin/perl -MPOSIX -e 'POSIX::setsid(); sleep 3' & \
             wait",
        );
        assert_eq!(wait_for(&agent, Duration::ZERO, 2), 2);
        // The same commands each time they are found.
        assert_eq!(
            commands(agent.id() as i32, Duration::ZERO),
            commands(agent.id() as i32, Duration::ZERO)
        );
        assert!(commands(agent.id() as i32, Duration::from_secs(3600)).is_empty());
        assert!(commands(-1, Duration::ZERO).is_empty());
        stop(agent);
    }

    #[test]
    fn a_command_counts_until_it_ends() {
        let agent =
            agent("/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); select(undef,undef,undef,1)' & wait");
        assert_eq!(wait_for(&agent, Duration::ZERO, 1), 1);
        assert_eq!(wait_for(&agent, Duration::ZERO, 0), 0);
        stop(agent);
    }
}
