//! PL22: Stop ends what the agent started. While a task runs, its supervisor keeps a
//! record of every process seen in the agent's tree, in any session or group (a
//! command in a session of its own, a dev server, an MCP server), by its ID and start
//! time. On Stop, after the agent's own 750 ms, each recorded process still alive with
//! the same start time is sent SIGTERM, and SIGKILL after another 750 ms; one that
//! can't be ended is named. A process ID reused by another program has another start
//! time, so it is never signalled; nothing is ever signalled by its working folder
//! (the user's own editor and shell may be in the workspace).
//!
//! Which recorded processes Stop ends (PL22 review): those in the agent's tree and
//! session at the moment of Stop; and any other (a command in a session of its own, a
//! daemon, whether or not still below the agent) only when its working folder is in the
//! task's workspace or one of its copies and it isn't a server shared by every task and
//! the user's own tools (an ssh ControlMaster, watchman, gpg-agent, tmux, …), so a
//! Gradle daemon (working in ~/.gradle) or a shared ssh master is kept. The rest are kept
//! and named on the task. The working folder only narrows what is ended; it never
//! selects a process. A daemon whose middle process exits the instant it forks (the
//! classic double fork) can't be followed and isn't recorded.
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
    /// The task's workspace and its copies' (canonical).
    places: Vec<std::path::PathBuf>,
    /// The agent's tree at Stop, and its session: what is in both ends whatever its
    /// folder.
    at_stop: BTreeSet<i32>,
    session: i32,
}

/// Servers shared by every task and the user's own tools, never ended by a task's
/// Stop once they left its tree.
const SHARED: &[&str] = &[
    "ssh",
    "ssh-agent",
    "gpg-agent",
    "watchman",
    "tmux",
    "screen",
    "sccache",
    "mosh-server",
    "zellij",
    "emacs",
    "nvim",
    "Code Helper",
    "code",
    "cursor",
];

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

    /// The task's workspace and its copies': a process that left the tree ends only
    /// when it works in one of them.
    pub fn places(mut self, places: impl IntoIterator<Item = std::path::PathBuf>) -> Self {
        self.places = places
            .into_iter()
            .filter_map(|p| p.canonicalize().ok())
            .collect();
        self
    }

    /// At Stop: what the agent's tree holds now (before any signal).
    pub fn stopping(&mut self, agent: i32) {
        self.look(agent, true);
        self.at_stop = tree(agent).into_iter().map(|(pid, _)| pid).collect();
        self.session = unsafe { libc::getsid(agent) };
    }

    /// Whether Stop ends this recorded process (see the module's notes).
    fn ends(&self, pid: i32) -> bool {
        // The agent's own: in its tree and its session (its shells, its tools).
        if self.at_stop.contains(&pid) && unsafe { libc::getsid(pid) } == self.session {
            return true;
        }
        // A server of a command's (a session of its own), whether or not it is still
        // below the agent: only one working in the task's places, never a shared one.
        let name = crate::workspace_holders::name(pid as u32);
        if SHARED.iter().any(|shared| name == *shared) {
            return false;
        }
        crate::workspace_holders::cwd(pid as u32)
            .is_some_and(|cwd| self.places.iter().any(|place| cwd.starts_with(place)))
    }

    /// macOS: starts recording each fork in `agent`'s tree as it happens.
    pub fn watch_forks(&mut self, agent: i32) {
        #[cfg(target_os = "macos")]
        {
            self.forks = ForkWatch::start(agent, self.places.clone());
        }
        #[cfg(not(target_os = "macos"))]
        let _ = agent;
    }

    /// Looks at the tree at most every `LOOK` (`now` forces a look, as Stop does);
    /// forgets processes that ended. Whether it looked.
    pub fn look(&mut self, agent: i32, now: bool) -> bool {
        let Some(due) = self.due(now) else {
            return false;
        };
        let found = due.gather(agent);
        self.absorb(found);
        true
    }

    /// What a look now would read (ST10: read without the record, by `Looker`),
    /// or nothing when no look is due; marks it as done.
    fn due(&mut self, now: bool) -> Option<Due> {
        if !now && self.looked.is_some_and(|at| at.elapsed() < LOOK) {
            return None;
        }
        self.looked = Some(Instant::now());
        let search = now || self.searched.is_none_or(|at| at.elapsed() >= SEARCH);
        if search {
            self.searched = Some(Instant::now());
        }
        Some(Due {
            search,
            marker: self.marker.clone(),
            task: self.task.clone(),
        })
    }

    /// Takes in what a look found: forgets processes that ended, adds the new.
    fn absorb(&mut self, found: Vec<Process>) {
        self.seen.retain(|&process| alive(process));
        #[cfg(target_os = "macos")]
        let found = {
            let mut found = found;
            if let Some(forks) = &self.forks {
                found.extend(std::mem::take(&mut *forks.found.lock().unwrap()));
            }
            found
        };
        for process in found {
            if self.seen.len() >= LIMIT {
                break;
            }
            self.seen.insert(process);
        }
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

    /// Ends the recorded processes still alive that Stop ends: SIGTERM, then SIGKILL
    /// after `grace`. Returns, as "name (pid)", the ones still running after that and
    /// those kept as shared or working elsewhere ("…, kept: shared").
    pub fn end(&self, grace: Duration) -> Vec<String> {
        let (ending, kept): (BTreeSet<Process>, BTreeSet<Process>) = self
            .seen
            .iter()
            .filter(|&&p| alive(p))
            .partition(|&&(pid, _)| self.ends(pid));
        let mut names = end(&ending, grace);
        names.extend(kept.iter().filter(|&&p| alive(p)).map(|&(pid, _)| {
            format!(
                "{} ({pid}), kept: it works outside the task or is shared",
                name(pid)
            )
        }));
        names
    }

    #[cfg(test)]
    pub fn seen(&self) -> &BTreeSet<Process> {
        &self.seen
    }
}

/// What one look reads: the tree always, and every `SEARCH` what holds the marker
/// and (Linux) what carries the task's ID.
struct Due {
    search: bool,
    marker: Option<std::path::PathBuf>,
    #[cfg_attr(target_os = "macos", allow(dead_code))]
    task: String,
}

impl Due {
    fn gather(&self, agent: i32) -> Vec<Process> {
        let mut found = tree(agent);
        if self.search {
            if let Some(marker) = &self.marker {
                found.extend(holding(marker));
            }
            #[cfg(not(target_os = "macos"))]
            if !self.task.is_empty() {
                found.extend(carrying(&self.task));
            }
        }
        found
    }
}

/// ST10: the record's looks on a thread of their own. A look reads `/proc` for
/// the agent's tree every `LOOK` and, every `SEARCH`, for every process of the
/// account; on a large shared host that took long enough to hold the
/// supervisor's loop, which carries the terminal's keys, output and resizes
/// (PL22 put it there in 0.4.1). The loop now only reads the commands count;
/// the record is locked only to take in what a look found, never while reading.
pub struct Looker {
    record: std::sync::Arc<std::sync::Mutex<Record>>,
    commands: std::sync::Arc<std::sync::atomic::AtomicUsize>,
    paused: std::sync::Arc<std::sync::atomic::AtomicBool>,
    quit: std::sync::Arc<std::sync::atomic::AtomicBool>,
    thread: Option<std::thread::JoinHandle<()>>,
}

impl Looker {
    /// Starts looking at `agent`'s tree for `record` (its forks watched already).
    pub fn start(record: Record, agent: i32) -> Self {
        Self::start_slowed(record, agent, Duration::ZERO)
    }

    /// As `start`, each of its own looks taking `slow` longer (tests: a large host).
    fn start_slowed(record: Record, agent: i32, slow: Duration) -> Self {
        use std::sync::{
            atomic::{AtomicBool, AtomicUsize, Ordering},
            Arc, Mutex,
        };
        let record = Arc::new(Mutex::new(record));
        let commands = Arc::new(AtomicUsize::new(0));
        let paused = Arc::new(AtomicBool::new(false));
        let quit = Arc::new(AtomicBool::new(false));
        let thread = {
            let (record, commands, paused, quit) = (
                record.clone(),
                commands.clone(),
                paused.clone(),
                quit.clone(),
            );
            std::thread::Builder::new()
                .name("stop-record".into())
                .spawn(move || loop {
                    if quit.load(Ordering::SeqCst) {
                        return;
                    }
                    if !paused.load(Ordering::SeqCst) {
                        let due = record.lock().unwrap().due(false);
                        if let Some(due) = due {
                            if !slow.is_zero() {
                                std::thread::sleep(slow);
                            }
                            let found = due.gather(agent);
                            let mut record = record.lock().unwrap();
                            // A Stop (or the agent's exit) meanwhile: Stop took its own
                            // last look; what this one found, perhaps started after
                            // Stop, is dropped, as no look followed Stop before.
                            if !paused.load(Ordering::SeqCst) {
                                record.absorb(found);
                                commands.store(record.commands(agent), Ordering::SeqCst);
                            }
                        }
                    }
                    std::thread::park_timeout(LOOK);
                })
                .map_err(|error| {
                    // Stop then records only its own last look (and, on macOS, the forks).
                    eprintln!("Stop's process record couldn't start its thread: {error}");
                })
                .ok()
        };
        Self {
            record,
            commands,
            paused,
            quit,
            thread,
        }
    }

    /// The commands in sessions other than the agent's after the latest look.
    pub fn commands(&self) -> usize {
        self.commands.load(std::sync::atomic::Ordering::SeqCst)
    }

    /// No more looks (the agent exited, or Stop took the last one).
    pub fn pause(&self) {
        self.paused.store(true, std::sync::atomic::Ordering::SeqCst);
    }

    /// At Stop: the last look, on the caller, as `Record::stopping`.
    pub fn stopping(&self, agent: i32) {
        self.pause();
        self.record.lock().unwrap().stopping(agent);
    }

    /// Ends what Stop ends (`Record::end`).
    pub fn end(&self, grace: Duration) -> Vec<String> {
        self.record.lock().unwrap().end(grace)
    }

    #[cfg(test)]
    fn with<T>(&self, read: impl FnOnce(&Record) -> T) -> T {
        read(&self.record.lock().unwrap())
    }
}

impl Drop for Looker {
    /// Ends the thread without waiting: a look in flight (seconds on a large host)
    /// finishes on its own and is dropped, never delaying the supervisor's exit.
    fn drop(&mut self) {
        self.pause();
        self.quit.store(true, std::sync::atomic::Ordering::SeqCst);
        if let Some(thread) = self.thread.take() {
            thread.thread().unpark();
        }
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
    fn start(agent: i32, places: Vec<std::path::PathBuf>) -> Option<Self> {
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
                        fflags: libc::NOTE_FORK | libc::NOTE_EXIT,
                        data: 0,
                        udata: std::ptr::null_mut(),
                    };
                    unsafe {
                        libc::kevent(queue, &change, 1, std::ptr::null_mut(), 0, std::ptr::null())
                    };
                };
                // Each process watched, by ID, with the number no other gets.
                let mut watched: BTreeMap<i32, u64> = BTreeMap::new();
                // Records what `from` has forked, and what those have, watching each.
                // Children are read after the watch began, so a fork is in the one or
                // the other; those of a process already gone, by who forked them.
                let follow = |watched: &mut BTreeMap<i32, u64>, from: (i32, u64)| {
                    let mut walk = vec![from];
                    while let Some((parent, number)) = walk.pop() {
                        let lives = || {
                            crate::platform::process_started(parent as u32).is_some()
                                && crate::platform::lineage(parent).is_some_and(|l| l.0 == number)
                        };
                        let mut children = crate::platform::children(parent, LIMIT);
                        if !lives() {
                            children = crate::platform::forked_by(number);
                        }
                        for child in children {
                            let (Some(started), Some((own, _))) = (
                                crate::platform::process_started(child as u32),
                                crate::platform::lineage(child),
                            ) else {
                                continue;
                            };
                            {
                                let mut found = found_in.lock().unwrap();
                                if found.len() < LIMIT {
                                    found.insert((child, started));
                                }
                            }
                            if watched.get(&child) != Some(&own) && watched.len() < LIMIT {
                                watched.insert(child, own);
                                watch(child);
                                walk.push((child, own));
                            }
                        }
                    }
                };
                watch(agent);
                if let Some((number, _)) = crate::platform::lineage(agent) {
                    watched.insert(agent, number);
                    follow(&mut watched, (agent, number));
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
                    let session = unsafe { libc::getsid(agent) };
                    for event in events.iter().take(count.max(0) as usize) {
                        let parent = event.ident as i32;
                        let Some(&number) = watched.get(&parent) else {
                            continue;
                        };
                        // Gone: no longer watched (kqueue drops it too). One event tells a
                        // fork and the exit right after it.
                        let gone = event.fflags & libc::NOTE_EXIT != 0;
                        if gone {
                            watched.remove(&parent);
                        }
                        if event.fflags & libc::NOTE_FORK == 0 {
                            continue;
                        }
                        // Followed only while it is the agent's: in its session, or
                        // working in the task's places (a command that detached there).
                        // One that is gone can't be asked; it was when it was found.
                        let ours = gone
                            || crate::platform::process_started(parent as u32).is_none()
                            || unsafe { libc::getsid(parent) } == session
                            || crate::workspace_holders::cwd(parent as u32)
                                .is_some_and(|cwd| places.iter().any(|p| cwd.starts_with(p)));
                        if ours {
                            follow(&mut watched, (parent, number));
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
    crate::workspace_holders::using_own(marker, LIMIT)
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
        // ST10: another account's environment can't be read anyway; skip it
        // before anything else is read.
        if pid <= 1 || pid == me || !crate::platform::owned(pid as u32) {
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

    /// An agent like the supervisor's: the leader of its own session, in `folder`.
    fn agent_in(folder: &std::path::Path, script: &str) -> Child {
        let mut command = Command::new("/bin/sh");
        command.args(["-c", script]).current_dir(folder);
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
    fn the_looker_counts_and_ends_a_command_without_the_loop() {
        let dir = tempfile::tempdir().unwrap();
        let mut agent = agent_in(dir.path(), &format!(
            "/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{}/server\"); print F $$; close F; sleep 60' & wait",
            dir.path().display()
        ));
        let server = pid_file(dir.path(), "server");
        let pid = agent.id() as i32;
        let mut record = Record::new("", None).places([dir.path().to_path_buf()]);
        record.watch_forks(pid);
        let looker = Looker::start(record, pid);
        // Nobody calls it: its own thread looks and counts.
        assert!(until(|| looker.commands() == 1), "counted by the looker");
        looker.stopping(pid);
        unsafe { libc::kill(-pid, libc::SIGKILL) };
        agent.wait().unwrap();
        assert!(running(server), "the agent's own signals don't reach it");
        assert!(looker.end(Duration::from_millis(750)).is_empty());
        assert!(until(|| !running(server)), "ended by Stop");
        drop(looker);
    }

    #[test]
    fn a_slow_look_holds_neither_the_count_nor_the_record() {
        let dir = tempfile::tempdir().unwrap();
        let mut agent = agent_in(dir.path(), "sleep 30");
        let pid = agent.id() as i32;
        let looker = Looker::start_slowed(Record::new("", None), pid, Duration::from_millis(400));
        // Inside the first look's read.
        std::thread::sleep(Duration::from_millis(150));
        let started = Instant::now();
        let _ = looker.commands();
        let seen = looker.with(|record| record.seen().len());
        let waited = started.elapsed();
        assert!(
            waited < Duration::from_millis(100),
            "the loop's side waited {waited:?} during a look ({seen} seen)"
        );
        // Dropping it mid-look doesn't wait for the look.
        let dropped = Instant::now();
        drop(looker);
        assert!(dropped.elapsed() < Duration::from_millis(100));
        unsafe { libc::kill(-pid, libc::SIGKILL) };
        agent.wait().unwrap();
    }

    #[test]
    fn a_look_in_flight_at_stop_adds_nothing_started_after_it() {
        let dir = tempfile::tempdir().unwrap();
        // The agent starts a command of its own 300 ms in: after Stop's look, before
        // the slowed look in flight reads the tree.
        let mut agent = agent_in(dir.path(), &format!(
            "sleep 0.3; /usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{}/late\"); print F $$; close F; sleep 60' & wait",
            dir.path().display()
        ));
        let pid = agent.id() as i32;
        let looker = Looker::start_slowed(
            Record::new("", None).places([dir.path().to_path_buf()]),
            pid,
            Duration::from_millis(700),
        );
        std::thread::sleep(Duration::from_millis(100));
        looker.stopping(pid);
        let late = pid_file(dir.path(), "late");
        // Past the look in flight.
        std::thread::sleep(Duration::from_millis(900));
        assert!(
            !looker.with(|record| record.seen().iter().any(|p| p.0 == late)),
            "a process started after Stop was recorded"
        );
        assert!(looker.end(Duration::from_millis(200)).is_empty());
        assert!(running(late), "Stop never ends what started after it");
        unsafe { libc::kill(late, libc::SIGKILL) };
        unsafe { libc::kill(-pid, libc::SIGKILL) };
        agent.wait().unwrap();
        drop(looker);
    }

    #[test]
    fn a_command_in_its_own_session_is_counted_and_ended() {
        let dir = tempfile::tempdir().unwrap();
        // A dev server: a session of its own, with a child of its own.
        let mut agent = agent_in(dir.path(), &format!(
            "/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{}/server\"); print F $$; close F; \
               if (!fork) {{ open(G, \">{}/child\"); print G $$; close G; sleep 60; exit }} sleep 60' & wait",
            dir.path().display(),
            dir.path().display()
        ));
        let (server, child) = (
            pid_file(dir.path(), "server"),
            pid_file(dir.path(), "child"),
        );
        let mut record = Record::new("", None).places([dir.path().to_path_buf()]);
        assert!(until(|| {
            record.look(agent.id() as i32, true);
            record.seen().iter().any(|p| p.0 == child)
        }));
        assert_eq!(record.commands(agent.id() as i32), 1);
        record.stopping(agent.id() as i32);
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
        let mut agent = agent_in(dir.path(), &format!(
            "/usr/bin/perl -MPOSIX -e 'if (!fork) {{ POSIX::setsid(); if (!fork) {{ open(F, \">{}/daemon\"); print F $$; close F; sleep 60; exit }} sleep 1; exit }} wait; sleep 60'",
            dir.path().display()
        ));
        let daemon = pid_file(dir.path(), "daemon");
        let mut record = Record::new("", None).places([dir.path().to_path_buf()]);
        assert!(until(|| {
            record.look(agent.id() as i32, true);
            record.seen().iter().any(|p| p.0 == daemon)
        }));
        // Detached now: no longer in the agent's tree.
        assert!(until(|| !tree(agent.id() as i32)
            .iter()
            .any(|p| p.0 == daemon)));
        record.stopping(agent.id() as i32);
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
        agent.current_dir(dir.path()).args(["-c", WRAPPER, marker.to_str().unwrap(), "/bin/sh", "-c", &format!(
            "/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{}/detached\"); print F $$; close F; sleep 60' & exit 0",
            dir.path().display()
        )]);
        let mut agent = agent.spawn().unwrap();
        agent.wait().unwrap();
        let detached = pid_file(dir.path(), "detached");
        let mut record =
            Record::new("pl22-marker", Some(marker)).places([dir.path().to_path_buf()]);
        record.stopping(agent.id() as i32);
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
        agent.current_dir(dir.path()).env("ATLAS_SESSION_ID", &task).args(["-c", &format!(
            "/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{}/detached\"); print F $$; close F; sleep 60' & exit 0",
            dir.path().display()
        )]);
        let mut agent = agent.spawn().unwrap();
        agent.wait().unwrap();
        let detached = pid_file(dir.path(), "detached");
        let mut record = Record::new(&task, None).places([dir.path().to_path_buf()]);
        record.stopping(agent.id() as i32);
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
        let mut agent = agent_in(dir.path(), &format!(
            "sleep 0.5; /bin/sh -c \"/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \\\">{}/fast\\\"); print F \\$\\$; close F; sleep 60' 9<&- & exit 0\"; sleep 60",
            dir.path().display()
        ));
        let mut record = Record::new("", None).places([dir.path().to_path_buf()]);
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

    /// Forty shells one after another, each gone and waited for as soon as its program
    /// runs: every program is recorded.
    #[cfg(target_os = "macos")]
    #[test]
    fn every_fork_of_shells_gone_at_once_is_recorded() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("fast.pl"),
            "use POSIX; if (fork) { POSIX::_exit(0) } POSIX::setsid(); POSIX::close(9); \
             open(F, \">$ARGV[0].new\"); print F $$; close F; rename(\"$ARGV[0].new\", $ARGV[0]); sleep 60;",
        )
        .unwrap();
        let at = dir.path().display();
        let mut agent = agent_in(
            dir.path(),
            &format!("sleep 0.5; for i in $(seq 40); do /usr/bin/perl {at}/fast.pl {at}/fast$i; done; sleep 60"),
        );
        let mut record = Record::new("", None).places([dir.path().to_path_buf()]);
        record.watch_forks(agent.id() as i32);
        let fast: Vec<i32> = (1..=40)
            .map(|i| pid_file(dir.path(), &format!("fast{i}")))
            .collect();
        std::thread::sleep(Duration::from_millis(300));
        record.look(agent.id() as i32, true);
        let missed = fast
            .iter()
            .filter(|pid| !record.seen().iter().any(|p| p.0 == **pid))
            .count();
        unsafe { libc::kill(-(agent.id() as i32), libc::SIGKILL) };
        agent.wait().unwrap();
        for pid in &fast {
            unsafe { libc::kill(*pid, libc::SIGKILL) };
        }
        assert_eq!(missed, 0, "of {} programs", fast.len());
    }

    #[test]
    fn servers_in_sessions_of_their_own_end_only_when_the_tasks_and_not_shared() {
        let dir = tempfile::tempdir().unwrap();
        let (place, elsewhere) = (dir.path().join("workspace"), dir.path().join("elsewhere"));
        std::fs::create_dir_all(&place).unwrap();
        std::fs::create_dir_all(&elsewhere).unwrap();
        // A program named tmux (the process name is the executable's).
        std::fs::create_dir(dir.path().join("bin")).unwrap();
        std::fs::write(
            dir.path().join("bin/tmux.c"),
            "#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n",
        )
        .unwrap();
        let built = Command::new("cc")
            .args([
                "-o",
                dir.path().join("bin/tmux").to_str().unwrap(),
                dir.path().join("bin/tmux.c").to_str().unwrap(),
            ])
            .status();
        if !built.is_ok_and(|s| s.success()) {
            eprintln!("no C compiler: the shared-server case is skipped");
            return;
        }
        let marks = dir.path().display();
        // Below the agent: its own helper (same session); a server named tmux working
        // in the workspace and a daemon working elsewhere (sessions of their own); a
        // dev server in the workspace (a session of its own).
        let script = format!(
            "/usr/bin/perl -MPOSIX -e '\
               if (!fork) {{ open(F, \">{marks}/helper\"); print F $$; close F; sleep 60; exit }} \
               if (!fork) {{ POSIX::setsid(); open(F, \">{marks}/tmux\"); print F $$; close F; exec(\"{tmux}\", \"60\") }} \
               if (!fork) {{ POSIX::setsid(); chdir(\"{elsewhere}\"); open(F, \">{marks}/away\"); print F $$; close F; sleep 60; exit }} \
               if (!fork) {{ POSIX::setsid(); open(F, \">{marks}/dev\"); print F $$; close F; sleep 60; exit }} \
               sleep 60'",
            tmux = dir.path().join("bin/tmux").display(),
            elsewhere = elsewhere.display()
        );
        let mut agent = agent_in(&place, &script);
        let pids: Vec<i32> = ["helper", "tmux", "away", "dev"]
            .iter()
            .map(|n| pid_file(dir.path(), n))
            .collect();
        let mut record = Record::new("", None).places([place.clone()]);
        assert!(
            until(|| {
                record.look(agent.id() as i32, true);
                pids.iter()
                    .all(|pid| record.seen().iter().any(|p| p.0 == *pid))
            }),
            "{pids:?} {:?} {:?}",
            record.seen(),
            tree(agent.id() as i32)
        );
        std::thread::sleep(Duration::from_millis(200));
        record.stopping(agent.id() as i32);
        unsafe { libc::kill(-(agent.id() as i32), libc::SIGKILL) };
        agent.wait().unwrap();
        let named = record.end(Duration::from_millis(500));
        let [helper, tmux, away, dev] = pids[..] else {
            unreachable!()
        };
        assert!(
            until(|| !running(helper) && !running(dev)),
            "the agent's own and its dev server end"
        );
        assert!(
            running(tmux) && running(away),
            "the shared server and the one working elsewhere are kept: {named:?}"
        );
        assert_eq!(
            named.iter().filter(|n| n.contains("kept")).count(),
            2,
            "{named:?}"
        );
        unsafe {
            libc::kill(tmux, libc::SIGKILL);
            libc::kill(away, libc::SIGKILL);
        }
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
