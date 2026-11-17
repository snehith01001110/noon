//! PL22: Stop ends what the agent started. While a task runs, its supervisor keeps a
//! record of every process seen in the agent's tree, in any session or group (a
//! command in a session of its own, a dev server, an MCP server), by its ID and start
//! time. On Stop, after the agent's own 750 ms, each recorded process still alive with
//! the same start time is sent SIGTERM, and SIGKILL after another 750 ms; one that
//! can't be ended is named. A process ID reused by another program has another start
//! time, so it is never signalled; nothing is ever signalled by its working folder
//! (the user's own editor and shell may be in the workspace).
//!
//! Seen four ways: on macOS, at once, each fork in the tree (a thread waits on kqueue
//! for every recorded process's forks and walks the forking process's children right
//! then, so a shell's `&` of a program that detaches is recorded while that shell
//! still lives); what is in the tree at a look (every half second, and once more
//! at Stop); and, every five seconds and at Stop, what holds the task's marker open
//! (the supervisor starts the agent through `/bin/sh -c 'exec 9<"$0"; exec "$@"'`,
//! so the agent, the same process, holds `<data>/stop-marks/<task>` as descriptor 9
//! and everything it starts inherits it), and on Linux every process whose
//! environment carries this task's `ATLAS_SESSION_ID` (macOS shows no other
//! process's environment). The last two find a command that left the tree at once (a
//! shell's `&` of a program that calls `setsid`). A program that closes its inherited
//! descriptors, clears its environment and detaches between two looks is missed.

use std::{
    collections::{BTreeMap, BTreeSet},
    time::{Duration, Instant},
};

/// One process: its ID and its start time (microseconds since the epoch).
pub type Process = (i32, u64);
/// Bounds one walk of the tree and the record.
const LIMIT: usize = 4096;
/// How often the supervisor looks at the tree while the agent runs.
pub const LOOK: Duration = Duration::from_millis(500);

/// Every process below `agent` now, in any session or group.
pub fn tree(agent: i32) -> Vec<Process> {
    let mut found = Vec::new();
    let mut walk = vec![agent];
    while let Some(parent) = walk.pop() {
        for child in crate::platform::children(parent, LIMIT) {
            let Some(started) = crate::platform::process_started(child as u32) else {
                continue;
            };
            found.push((child, started));
            walk.push(child);
            if found.len() >= LIMIT {
                return found;
            }
        }
    }
    found
}

/// What a task's supervisor has seen of its agent's tree.
#[derive(Default)]
pub struct Record {
    seen: BTreeSet<Process>,
    looked: Option<Instant>,
    /// The task's ID, as the agent's environment carries it (searched on Linux).
    #[cfg_attr(target_os = "macos", allow(dead_code))]
    task: String,
    /// The task's marker, which the agent and what it starts hold open.
    marker: Option<std::path::PathBuf>,
    searched: Option<Instant>,
    /// macOS: what the fork watcher recorded since the last look.
    #[cfg(target_os = "macos")]
    forks: Option<ForkWatch>,
}

/// Creates the task's marker in the data folder (empty; kept while the supervisor runs).
pub fn marker(data: &std::path::Path, task: &str) -> std::io::Result<std::path::PathBuf> {
    let folder = data.join("stop-marks");
    std::fs::create_dir_all(&folder)?;
    let path = folder.join(task);
    std::fs::write(&path, b"")?;
    path.canonicalize()
}

/// The agent's command through the marker's shell: `/bin/sh -c 'exec 9<"$0"; exec "$@"'
/// <marker> <program>`; the arguments added after it reach the program.
pub const WRAPPER: &str = "exec 9<\"$0\" && exec \"$@\"";

/// How often the environment of this account's processes is searched for the task.
pub const SEARCH: Duration = Duration::from_secs(5);

impl Record {
    pub fn new(task: &str, marker: Option<std::path::PathBuf>) -> Self {
        Self {
            task: task.to_owned(),
            marker,
            ..Default::default()
        }
    }

    /// macOS: starts recording each fork in `agent`'s tree as it happens.
    pub fn watch_forks(&mut self, agent: i32) {
        #[cfg(target_os = "macos")]
        {
            self.forks = ForkWatch::start(agent);
        }
        #[cfg(not(target_os = "macos"))]
        let _ = agent;
    }

    /// Looks at the tree at most every `LOOK` (`now` forces a look, as Stop does);
    /// forgets processes that ended. Whether it looked.
    pub fn look(&mut self, agent: i32, now: bool) -> bool {
        if !now && self.looked.is_some_and(|at| at.elapsed() < LOOK) {
            return false;
        }
        self.looked = Some(Instant::now());
        self.seen.retain(|&process| alive(process));
        let mut found = tree(agent);
        #[cfg(target_os = "macos")]
        if let Some(forks) = &self.forks {
            found.extend(std::mem::take(&mut *forks.found.lock().unwrap()));
        }
        if now || self.searched.is_none_or(|at| at.elapsed() >= SEARCH) {
            self.searched = Some(Instant::now());
            if let Some(marker) = &self.marker {
                found.extend(holding(marker));
            }
            #[cfg(not(target_os = "macos"))]
            if !self.task.is_empty() {
                found.extend(carrying(&self.task));
            }
        }
        for process in found {
            if self.seen.len() >= LIMIT {
                break;
            }
            self.seen.insert(process);
        }
        true
    }

    /// The commands still running in sessions other than the agent's own (one per
    /// session): what Stop Task… says it will also end.
    pub fn commands(&self, agent: i32) -> usize {
        let own = unsafe { libc::getsid(agent) };
        let mut sessions = BTreeMap::new();
        for &(pid, started) in &self.seen {
            if !alive((pid, started)) {
                continue;
            }
            let session = unsafe { libc::getsid(pid) };
            if session > 0 && session != own {
                sessions.insert(session, ());
            }
        }
        sessions.len()
    }

    /// Ends every recorded process still alive: SIGTERM, then SIGKILL after `grace`.
    /// Returns the ones still running after that, as "name (pid)".
    pub fn end(&self, grace: Duration) -> Vec<String> {
        end(&self.seen, grace)
    }

    #[cfg(test)]
    pub fn seen(&self) -> &BTreeSet<Process> {
        &self.seen
    }
}

/// macOS: a thread that learns each fork in the agent's tree from kqueue and records
/// the new process at once (the forking process's children, walked right then).
#[cfg(target_os = "macos")]
struct ForkWatch {
    found: std::sync::Arc<std::sync::Mutex<BTreeSet<Process>>>,
    stop: std::sync::Arc<std::sync::atomic::AtomicBool>,
}

#[cfg(target_os = "macos")]
impl ForkWatch {
    fn start(agent: i32) -> Option<Self> {
        use std::sync::{atomic::AtomicBool, Arc, Mutex};
        let queue = unsafe { libc::kqueue() };
        if queue < 0 {
            return None;
        }
        let found = Arc::new(Mutex::new(BTreeSet::new()));
        let stop = Arc::new(AtomicBool::new(false));
        let (found_in, stop_in) = (found.clone(), stop.clone());
        let started = std::thread::Builder::new()
            .name("atlas-fork-watch".into())
            .spawn(move || {
                let watch = |pid: i32| {
                    let change = libc::kevent {
                        ident: pid as usize,
                        filter: libc::EVFILT_PROC,
                        flags: libc::EV_ADD,
                        fflags: libc::NOTE_FORK,
                        data: 0,
                        udata: std::ptr::null_mut(),
                    };
                    unsafe {
                        libc::kevent(queue, &change, 1, std::ptr::null_mut(), 0, std::ptr::null())
                    };
                };
                let mut watched = BTreeSet::new();
                watched.insert(agent);
                watch(agent);
                for (pid, started) in tree(agent) {
                    found_in.lock().unwrap().insert((pid, started));
                    if watched.insert(pid) {
                        watch(pid);
                    }
                }
                let timeout = libc::timespec {
                    tv_sec: 0,
                    tv_nsec: 200_000_000,
                };
                let mut events: [libc::kevent; 16] = unsafe { std::mem::zeroed() };
                while !stop_in.load(std::sync::atomic::Ordering::Relaxed) {
                    let count = unsafe {
                        libc::kevent(
                            queue,
                            std::ptr::null(),
                            0,
                            events.as_mut_ptr(),
                            16,
                            &timeout,
                        )
                    };
                    for event in events.iter().take(count.max(0) as usize) {
                        if event.fflags & libc::NOTE_FORK == 0 {
                            continue;
                        }
                        // The new child is still below the process that forked it.
                        let parent = event.ident as i32;
                        for (pid, started) in std::iter::once(parent)
                            .filter_map(|p| Some((p, crate::platform::process_started(p as u32)?)))
                            .chain(tree(parent))
                        {
                            let mut found = found_in.lock().unwrap();
                            if found.len() < LIMIT {
                                found.insert((pid, started));
                            }
                            drop(found);
                            if watched.len() < LIMIT && watched.insert(pid) {
                                watch(pid);
                            }
                        }
                    }
                }
                unsafe { libc::close(queue) };
            });
        if started.is_err() {
            unsafe { libc::close(queue) };
            return None;
        }
        Some(Self { found, stop })
    }
}

#[cfg(target_os = "macos")]
impl Drop for ForkWatch {
    fn drop(&mut self) {
        self.stop.store(true, std::sync::atomic::Ordering::Relaxed);
    }
}

/// Processes holding `marker` open (the task's descriptor 9, inherited).
pub fn holding(marker: &std::path::Path) -> Vec<Process> {
    crate::workspace_holders::using(marker, LIMIT)
        .into_iter()
        .filter_map(|(pid, _)| Some((pid as i32, crate::platform::process_started(pid)?)))
        .collect()
}

/// Processes of this account whose environment carries `ATLAS_SESSION_ID=<task>`
/// (Linux: macOS shows no other process's environment).
#[cfg(not(target_os = "macos"))]
pub fn carrying(task: &str) -> Vec<Process> {
    let wanted = format!("ATLAS_SESSION_ID={task}");
    let me = std::process::id() as i32;
    let mut found = Vec::new();
    for pid in pids() {
        if pid <= 1 || pid == me {
            continue;
        }
        let Some(started) = crate::platform::process_started(pid as u32) else {
            continue;
        };
        if environment(pid)
            .is_some_and(|env| env.split(|b| *b == 0).any(|e| e == wanted.as_bytes()))
        {
            found.push((pid, started));
            if found.len() >= LIMIT {
                break;
            }
        }
    }
    found
}

#[cfg(not(target_os = "macos"))]
fn pids() -> Vec<i32> {
    std::fs::read_dir("/proc")
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| e.file_name().to_str()?.parse().ok())
        .collect()
}

#[cfg(not(target_os = "macos"))]
fn environment(pid: i32) -> Option<Vec<u8>> {
    std::fs::read(format!("/proc/{pid}/environ")).ok()
}

/// The process with this ID is the one recorded: same start time, not a zombie.
pub fn alive((pid, started): Process) -> bool {
    pid > 1 && crate::platform::process_started(pid as u32) == Some(started)
}

fn signal(processes: &BTreeSet<Process>, signal: i32) {
    for &process in processes {
        // Checked right before each signal, so a reused ID is never sent one.
        if alive(process) {
            unsafe {
                libc::kill(process.0, signal);
            }
        }
    }
}

pub fn end(processes: &BTreeSet<Process>, grace: Duration) -> Vec<String> {
    let me = std::process::id() as i32;
    let processes: BTreeSet<Process> = processes
        .iter()
        .copied()
        .filter(|&(pid, _)| pid != me)
        .collect();
    if !processes.iter().any(|&p| alive(p)) {
        return Vec::new();
    }
    signal(&processes, libc::SIGTERM);
    let deadline = Instant::now() + grace;
    while Instant::now() < deadline && processes.iter().any(|&p| alive(p)) {
        std::thread::sleep(Duration::from_millis(25));
    }
    signal(&processes, libc::SIGKILL);
    let deadline = Instant::now() + Duration::from_millis(250);
    while Instant::now() < deadline && processes.iter().any(|&p| alive(p)) {
        std::thread::sleep(Duration::from_millis(10));
    }
    processes
        .iter()
        .filter(|&&p| alive(p))
        .map(|&(pid, _)| format!("{} ({pid})", name(pid)))
        .collect()
}

fn name(pid: i32) -> String {
    #[cfg(target_os = "macos")]
    {
        let mut buffer = [0u8; 256];
        let read = unsafe { libc::proc_name(pid, buffer.as_mut_ptr().cast(), buffer.len() as u32) };
        String::from_utf8_lossy(&buffer[..read.max(0) as usize]).into_owned()
    }
    #[cfg(not(target_os = "macos"))]
    {
        std::fs::read_to_string(format!("/proc/{pid}/comm"))
            .map(|s| s.trim().to_owned())
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        os::unix::process::CommandExt,
        process::{Child, Command},
    };

    /// An agent like the supervisor's: the leader of its own session.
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

    fn until(mut done: impl FnMut() -> bool) -> bool {
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline {
            if done() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        false
    }

    fn pid_file(dir: &std::path::Path, name: &str) -> i32 {
        let path = dir.join(name);
        assert!(until(
            || std::fs::read_to_string(&path).is_ok_and(|s| s.trim().parse::<i32>().is_ok())
        ));
        std::fs::read_to_string(&path)
            .unwrap()
            .trim()
            .parse()
            .unwrap()
    }

    fn running(pid: i32) -> bool {
        crate::platform::process_started(pid as u32).is_some()
    }

    #[test]
    fn a_command_in_its_own_session_is_counted_and_ended() {
        let dir = tempfile::tempdir().unwrap();
        // A dev server: a session of its own, with a child of its own.
        let mut agent = agent(&format!(
            "/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{}/server\"); print F $$; close F; \
               if (!fork) {{ open(G, \">{}/child\"); print G $$; close G; sleep 60; exit }} sleep 60' & wait",
            dir.path().display(),
            dir.path().display()
        ));
        let (server, child) = (
            pid_file(dir.path(), "server"),
            pid_file(dir.path(), "child"),
        );
        let mut record = Record::new("", None);
        assert!(until(|| {
            record.look(agent.id() as i32, true);
            record.seen().iter().any(|p| p.0 == child)
        }));
        assert_eq!(record.commands(agent.id() as i32), 1);
        // The agent ends first (Stop's own signals); the command stays, as today.
        unsafe { libc::kill(-(agent.id() as i32), libc::SIGKILL) };
        agent.wait().unwrap();
        assert!(
            running(server) && running(child),
            "the agent's own signals don't reach it"
        );
        assert!(record.end(Duration::from_millis(750)).is_empty());
        assert!(
            until(|| !running(server) && !running(child)),
            "ended by Stop"
        );
    }

    #[test]
    fn a_double_fork_seen_before_it_detaches_is_ended() {
        let dir = tempfile::tempdir().unwrap();
        // The intermediate waits a moment (as a shell's `&` does before it exits), then
        // leaves the daemon to launchd or init.
        let mut agent = agent(&format!(
            "/usr/bin/perl -MPOSIX -e 'if (!fork) {{ POSIX::setsid(); if (!fork) {{ open(F, \">{}/daemon\"); print F $$; close F; sleep 60; exit }} sleep 1; exit }} wait; sleep 60'",
            dir.path().display()
        ));
        let daemon = pid_file(dir.path(), "daemon");
        let mut record = Record::new("", None);
        assert!(until(|| {
            record.look(agent.id() as i32, true);
            record.seen().iter().any(|p| p.0 == daemon)
        }));
        // Detached now: no longer in the agent's tree.
        assert!(until(|| !tree(agent.id() as i32)
            .iter()
            .any(|p| p.0 == daemon)));
        record.look(agent.id() as i32, true);
        assert!(running(daemon));
        unsafe { libc::kill(-(agent.id() as i32), libc::SIGKILL) };
        agent.wait().unwrap();
        assert!(record.end(Duration::from_millis(750)).is_empty());
        assert!(until(|| !running(daemon)), "ended from the record");
    }

    #[test]
    fn a_command_that_left_the_tree_at_once_is_found_by_the_marker_it_holds() {
        let dir = tempfile::tempdir().unwrap();
        let marker = marker(dir.path(), "pl22-marker").unwrap();
        // The agent through the marker's shell; its `&` of a setsid program, gone at once.
        let mut agent = Command::new("/bin/sh");
        agent.args(["-c", WRAPPER, marker.to_str().unwrap(), "/bin/sh", "-c", &format!(
            "/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{}/detached\"); print F $$; close F; sleep 60' & exit 0",
            dir.path().display()
        )]);
        let mut agent = agent.spawn().unwrap();
        agent.wait().unwrap();
        let detached = pid_file(dir.path(), "detached");
        let mut record = Record::new("pl22-marker", Some(marker));
        record.look(agent.id() as i32, true);
        assert!(
            record.seen().iter().any(|p| p.0 == detached),
            "found by the marker it holds"
        );
        assert!(record.end(Duration::from_millis(750)).is_empty());
        assert!(until(|| !running(detached)));
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn a_command_that_left_the_tree_at_once_is_found_by_its_environment() {
        let dir = tempfile::tempdir().unwrap();
        let task = format!("pl22-{}", std::process::id());
        // A shell's `&` of a program that calls setsid, the shell gone at once: by the
        // first look it is already outside the agent's tree.
        let mut agent = Command::new("/bin/sh");
        agent.env("ATLAS_SESSION_ID", &task).args(["-c", &format!(
            "/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{}/detached\"); print F $$; close F; sleep 60' & exit 0",
            dir.path().display()
        )]);
        let mut agent = agent.spawn().unwrap();
        agent.wait().unwrap();
        let detached = pid_file(dir.path(), "detached");
        let mut record = Record::new(&task, None);
        record.look(agent.id() as i32, true);
        assert!(
            record.seen().iter().any(|p| p.0 == detached),
            "found by ATLAS_SESSION_ID"
        );
        // Another task's processes aren't this task's.
        assert!(!carrying("another-task").iter().any(|p| p.0 == detached));
        assert!(record.end(Duration::from_millis(750)).is_empty());
        assert!(until(|| !running(detached)));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn a_fork_is_recorded_as_it_happens_even_when_its_shell_is_gone_at_once() {
        let dir = tempfile::tempdir().unwrap();
        // An agent that waits, then runs a shell whose `&` of a setsid program ends at
        // once, and descriptors closed: neither the tree nor the marker finds it.
        let mut agent = agent(&format!(
            "sleep 0.5; /bin/sh -c \"/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \\\">{}/fast\\\"); print F \\$\\$; close F; sleep 60' 9<&- & exit 0\"; sleep 60",
            dir.path().display()
        ));
        let mut record = Record::new("", None);
        record.watch_forks(agent.id() as i32);
        let fast = pid_file(dir.path(), "fast");
        std::thread::sleep(Duration::from_millis(300));
        assert!(
            !tree(agent.id() as i32).iter().any(|p| p.0 == fast),
            "it left the tree"
        );
        record.look(agent.id() as i32, true);
        assert!(
            record.seen().iter().any(|p| p.0 == fast),
            "recorded at its fork"
        );
        unsafe { libc::kill(-(agent.id() as i32), libc::SIGKILL) };
        agent.wait().unwrap();
        assert!(record.end(Duration::from_millis(750)).is_empty());
        assert!(until(|| !running(fast)));
    }

    #[test]
    fn a_reused_process_id_is_never_signalled() {
        // A live process recorded with another start time stands for a process that
        // ended and whose ID was given to this one: it must survive.
        let mut other = Command::new("/bin/sleep").arg("30").spawn().unwrap();
        let pid = other.id() as i32;
        let started = crate::platform::process_started(pid as u32).unwrap();
        let stale = BTreeSet::from([(pid, started - 1_000_000)]);
        assert!(!alive((pid, started - 1_000_000)));
        assert!(end(&stale, Duration::from_millis(100)).is_empty());
        std::thread::sleep(Duration::from_millis(200));
        assert!(running(pid), "never signalled");
        // Recorded right, it is ended.
        assert!(end(
            &BTreeSet::from([(pid, started)]),
            Duration::from_millis(750)
        )
        .is_empty());
        other.wait().unwrap();
        assert!(!running(pid));
    }
}
