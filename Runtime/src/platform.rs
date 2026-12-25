//! The operating system's parts that differ between macOS (the app's own
//! runtime) and Linux (a host's runtime, SH0): child processes, background
//! priority, the memory footprint, returning freed memory, and which Git runs.
//! Everything else in the runtime is POSIX.

use std::ffi::CStr;
use std::fs::File;
use std::io;
use std::os::fd::AsRawFd;
use std::path::Path;
#[cfg(not(target_os = "macos"))]
use std::path::PathBuf;

/// The live children of `parent`, at most `limit`; empty when it's gone.
#[cfg(target_os = "macos")]
pub fn children(parent: i32, limit: usize) -> Vec<i32> {
    let mut pids = vec![0i32; 64];
    loop {
        let bytes = (pids.len() * std::mem::size_of::<i32>()) as libc::c_int;
        // The number of PIDs written, or less than one on failure.
        let count = unsafe { libc::proc_listchildpids(parent, pids.as_mut_ptr().cast(), bytes) };
        let Ok(count) = usize::try_from(count) else {
            return Vec::new();
        };
        if count < pids.len() || pids.len() >= limit {
            pids.truncate(count.min(pids.len()));
            pids.retain(|pid| *pid > 0);
            return pids;
        }
        pids.resize(pids.len() * 2, 0);
    }
}

/// The live children of `parent`, at most `limit`; empty when it's gone.
/// `/proc/<pid>/task/*/children` lists them where the kernel has
/// CONFIG_PROC_CHILDREN (every mainstream distribution); otherwise every
/// process's `stat` is read for its parent.
#[cfg(not(target_os = "macos"))]
pub fn children(parent: i32, limit: usize) -> Vec<i32> {
    if parent <= 0 {
        return Vec::new();
    }
    let tasks = PathBuf::from(format!("/proc/{parent}/task"));
    let mut pids = Vec::new();
    match std::fs::read_dir(&tasks) {
        Ok(entries) => {
            let mut supported = false;
            for entry in entries.flatten() {
                if let Ok(text) = std::fs::read_to_string(entry.path().join("children")) {
                    supported = true;
                    pids.extend(
                        text.split_whitespace()
                            .filter_map(|p| p.parse::<i32>().ok()),
                    );
                }
            }
            if !supported {
                pids = scan_parents(parent);
            }
        }
        Err(_) => return Vec::new(),
    }
    pids.retain(|pid| *pid > 0);
    pids.sort_unstable();
    pids.dedup();
    pids.truncate(limit);
    pids
}

#[cfg(not(target_os = "macos"))]
fn scan_parents(parent: i32) -> Vec<i32> {
    let Ok(entries) = std::fs::read_dir("/proc") else {
        return Vec::new();
    };
    entries
        .flatten()
        .filter_map(|entry| entry.file_name().to_str()?.parse::<i32>().ok())
        .filter(|pid| parent_of(*pid) == Some(parent))
        .collect()
}

/// A live process's parent.
#[cfg(target_os = "macos")]
pub fn parent_of(pid: i32) -> Option<i32> {
    let mut info: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as i32;
    let read = unsafe {
        let info = &mut info as *mut _ as *mut libc::c_void;
        libc::proc_pidinfo(pid, libc::PROC_PIDTBSDINFO, 0, info, size)
    };
    (pid > 0 && read == size).then_some(info.pbi_ppid as i32)
}

/// The parent field of `/proc/<pid>/stat`, read after the command's closing
/// parenthesis (a command name can hold spaces and parentheses).
#[cfg(not(target_os = "macos"))]
pub fn parent_of(pid: i32) -> Option<i32> {
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    let rest = &stat[stat.rfind(')')? + 1..];
    rest.split_whitespace().nth(1)?.parse().ok()
}

/// Lower this process's CPU and I/O priority (the code graph's indexer).
pub fn background() {
    #[cfg(target_os = "macos")]
    unsafe {
        libc::setpriority(libc::PRIO_DARWIN_PROCESS, 0, libc::PRIO_DARWIN_BG);
    }
    #[cfg(not(target_os = "macos"))]
    unsafe {
        libc::setpriority(libc::PRIO_PROCESS, 0, 19);
        // IOPRIO_WHO_PROCESS (1), this process (0), the idle class (3 << 13).
        // Failure leaves the default class.
        libc::syscall(libc::SYS_ioprio_set, 1, 0, 3 << 13);
    }
}

/// The process's live memory: macOS's physical footprint (what Activity
/// Monitor calls Memory), Linux's proportional set size.
pub fn resident() -> Option<u64> {
    #[cfg(target_os = "macos")]
    {
        let mut info: libc::rusage_info_v2 = unsafe { std::mem::zeroed() };
        let found = unsafe {
            libc::proc_pid_rusage(
                libc::getpid(),
                libc::RUSAGE_INFO_V2,
                (&mut info as *mut libc::rusage_info_v2).cast(),
            )
        };
        (found == 0).then_some(info.ri_phys_footprint)
    }
    #[cfg(not(target_os = "macos"))]
    {
        if let Ok(text) = std::fs::read_to_string("/proc/self/smaps_rollup") {
            if let Some(kib) = text
                .lines()
                .find_map(|line| line.strip_prefix("Pss:"))
                .and_then(|rest| rest.split_whitespace().next()?.parse::<u64>().ok())
            {
                return Some(kib * 1024);
            }
        }
        let statm = std::fs::read_to_string("/proc/self/statm").ok()?;
        let pages: u64 = statm.split_whitespace().nth(1)?.parse().ok()?;
        let page = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
        Some(pages * u64::try_from(page).ok()?)
    }
}

#[cfg(target_os = "macos")]
extern "C" {
    /// libSystem: returns free memory of `zone` (every zone for null) to the
    /// system, up to `goal` bytes (0: all it can).
    fn malloc_zone_pressure_relief(zone: *mut libc::c_void, goal: usize) -> usize;
}

/// Give the allocator's freed memory back to the system now.
pub fn release_memory() {
    #[cfg(target_os = "macos")]
    unsafe {
        malloc_zone_pressure_relief(std::ptr::null_mut(), 0);
    }
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    unsafe {
        libc::malloc_trim(0);
    }
    #[cfg(all(target_os = "linux", target_env = "musl"))]
    unsafe {
        libmimalloc_sys::mi_collect(true);
    }
}

/// The Git the runtime runs. macOS: Apple's, `/usr/bin/git` (the Command Line
/// Tools). Linux: the first `git` on the login PATH, then the usual folders,
/// resolved once; never a relative folder, so never one inside a repository.
pub fn git() -> &'static Path {
    // PL25: debug builds can run another Git (an older one built for the tests).
    #[cfg(debug_assertions)]
    {
        static TEST: std::sync::OnceLock<Option<std::path::PathBuf>> = std::sync::OnceLock::new();
        if let Some(path) = TEST.get_or_init(|| {
            std::env::var_os("ATLAS_TEST_GIT")
                .map(std::path::PathBuf::from)
                .filter(|p| p.is_absolute())
        }) {
            return path;
        }
    }
    #[cfg(target_os = "macos")]
    {
        Path::new("/usr/bin/git")
    }
    #[cfg(not(target_os = "macos"))]
    {
        static GIT: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();
        GIT.get_or_init(|| {
            let path = std::env::var_os("PATH").unwrap_or_default();
            std::env::split_paths(&path)
                .filter(|folder| folder.is_absolute())
                .chain(["/usr/bin", "/usr/local/bin", "/bin"].map(PathBuf::from))
                .map(|folder| folder.join("git"))
                .find(|candidate| is_executable(candidate))
                .unwrap_or_else(|| PathBuf::from("/usr/bin/git"))
        })
    }
}

#[cfg(not(target_os = "macos"))]
fn is_executable(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

/// A task's workspace watcher that couldn't start or stopped: on a host, the
/// log says the file-watch limits and their fix.
pub fn note_watch_state(task: &str, observation: &crate::git_activity::Metadata) {
    let unavailable = observation.kind == "observer_state" && observation.value == "unavailable";
    if unavailable && observation.source == crate::workspace_watch::SOURCE {
        if let Some(limit) = watch_limit_note() {
            diag!("task {task}: workspace watch unavailable. {limit}");
        }
    }
}

/// On Linux, the inotify limits a recursive watch (one watch per folder)
/// can run into, and their fix: a watcher that fails on a host is most often
/// out of watches, which inotify reports as "no space left on device" (SH0).
fn watch_limit_note() -> Option<String> {
    #[cfg(target_os = "linux")]
    {
        let read = |name: &str| {
            std::fs::read_to_string(format!("/proc/sys/fs/inotify/{name}"))
                .ok()
                .map(|text| text.trim().to_string())
        };
        let watches = read("max_user_watches")?;
        let instances = read("max_user_instances").unwrap_or_else(|| "?".into());
        Some(format!(
            "The computer's file-watch limits are {watches} watches and {instances} \
             watchers per user; if they were reached, run \
             `sudo sysctl fs.inotify.max_user_watches=524288 fs.inotify.max_user_instances=1024` \
             there. Changes and the agents' hooks keep working meanwhile."
        ))
    }
    #[cfg(not(target_os = "linux"))]
    {
        None
    }
}

/// Start time of a live process in microseconds since the epoch; `None` when no such
/// process is running. A PID with a different start time is a different process.
#[cfg(target_os = "macos")]
pub fn process_started(pid: u32) -> Option<u64> {
    const SZOMB: u32 = 5;
    let mut info: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as i32;
    let read = unsafe {
        libc::proc_pidinfo(
            pid as i32,
            libc::PROC_PIDTBSDINFO,
            0,
            &mut info as *mut _ as *mut libc::c_void,
            size,
        )
    };
    (read == size && info.pbi_status != SZOMB)
        .then(|| info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
}
/// macOS's number for a process, never given to another one, and its parent's as it was
/// at the fork: that one stays when the parent ends and launchd takes the process over.
#[cfg(target_os = "macos")]
pub fn lineage(pid: i32) -> Option<(u64, u64)> {
    // <sys/proc_info.h>'s private `proc_uniqidentifierinfo`.
    const PROC_PIDUNIQIDENTIFIERINFO: i32 = 17;
    #[repr(C)]
    #[derive(Default)]
    struct Identifiers {
        image: [u8; 16],
        own: u64,
        parent: u64,
        rest: [u64; 3],
    }
    let mut info = Identifiers::default();
    let size = std::mem::size_of::<Identifiers>() as i32;
    let read = unsafe {
        libc::proc_pidinfo(
            pid,
            PROC_PIDUNIQIDENTIFIERINFO,
            0,
            &mut info as *mut _ as *mut libc::c_void,
            size,
        )
    };
    (read == size && info.own != 0).then_some((info.own, info.parent))
}

/// Every process the one numbered `parent` (`lineage`) forked that still runs, wherever
/// it is now.
#[cfg(target_os = "macos")]
pub fn forked_by(parent: u64) -> Vec<i32> {
    let mut pids = vec![0i32; 4096];
    loop {
        let bytes = (pids.len() * std::mem::size_of::<i32>()) as libc::c_int;
        let count = unsafe { libc::proc_listallpids(pids.as_mut_ptr().cast(), bytes) };
        let count = usize::try_from(count).unwrap_or(0);
        if count < pids.len() {
            pids.truncate(count);
            break;
        }
        pids.resize(pids.len() * 2, 0);
    }
    pids.retain(|&pid| pid > 0 && lineage(pid).is_some_and(|(_, forker)| forker == parent));
    pids
}
/// Linux (a host, SH0): boot time plus the
/// `starttime` clock ticks from `/proc/<pid>/stat`, at the kernel's resolution.
#[cfg(not(target_os = "macos"))]
pub fn process_started(pid: u32) -> Option<u64> {
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    // The command name may hold spaces and parentheses; fields resume after the last ')'.
    let mut fields = stat.get(stat.rfind(')')? + 1..)?.split_whitespace();
    if fields.next()? == "Z" {
        return None;
    }
    // `starttime` is field 22; `state` (field 3) was just consumed.
    let ticks: u64 = fields.nth(18)?.parse().ok()?;
    let (boot, hertz) = boot_clock()?;
    Some(boot * 1_000_000 + ticks * 1_000_000 / hertz)
}

/// The boot time (seconds since the epoch) and the clock's ticks a second, read
/// once (ST10): `/proc/stat` grows with the machine's CPUs and interrupts, and
/// a large shared host made reading it for every process the cost of a look.
#[cfg(not(target_os = "macos"))]
fn boot_clock() -> Option<(u64, u64)> {
    static CLOCK: std::sync::OnceLock<(u64, u64)> = std::sync::OnceLock::new();
    if let Some(clock) = CLOCK.get() {
        return Some(*clock);
    }
    // A failed read isn't kept: the next call tries again.
    let boot: u64 = std::fs::read_to_string("/proc/stat")
        .ok()?
        .lines()
        .find_map(|line| line.strip_prefix("btime ")?.trim().parse().ok())?;
    let hertz = u64::try_from(unsafe { libc::sysconf(libc::_SC_CLK_TCK) })
        .ok()
        .filter(|&h| h > 0)?;
    Some(*CLOCK.get_or_init(|| (boot, hertz)))
}

/// Whether the Stop record's search reads this process (ST10: on a shared host,
/// other people's processes are skipped before anything else about them is
/// read; their environment and open files aren't readable to this account
/// anyway). A runtime run as root reads every process, as before.
#[cfg(not(target_os = "macos"))]
pub fn owned(pid: u32) -> bool {
    use std::os::unix::fs::MetadataExt;
    let me = unsafe { libc::geteuid() };
    me == 0 || std::fs::metadata(format!("/proc/{pid}")).is_ok_and(|m| m.uid() == me)
}

/// Peak resident memory (`getrusage`'s `ru_maxrss`) in bytes: macOS reports
/// bytes, Linux KiB.
pub fn peak_memory(who: libc::c_int) -> u64 {
    let mut usage: libc::rusage = unsafe { std::mem::zeroed() };
    if unsafe { libc::getrusage(who, &mut usage) } != 0 {
        return 0;
    }
    let peak = u64::try_from(usage.ru_maxrss).unwrap_or(0);
    if cfg!(target_os = "macos") {
        peak
    } else {
        peak * 1024
    }
}

/// The local hour and minute of a Unix time, in seconds.
pub fn local_time(seconds: i64) -> Option<(i32, i32)> {
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    // `time_t` isn't named: musl deprecates it while its width changes.
    #[allow(clippy::useless_conversion)]
    let seconds = std::convert::TryFrom::try_from(seconds).ok()?;
    let found = unsafe { libc::localtime_r(&seconds, &mut tm) };
    (!found.is_null()).then_some((tm.tm_hour, tm.tm_min))
}

/// The calling thread's `errno`.
pub fn errno() -> *mut libc::c_int {
    #[cfg(target_os = "macos")]
    unsafe {
        libc::__error()
    }
    #[cfg(not(target_os = "macos"))]
    unsafe {
        libc::__errno_location()
    }
}

/// Exchanges two names in one folder atomically: neither is ever missing.
pub fn swap(dir: &File, a: &CStr, b: &CStr) -> io::Result<()> {
    #[cfg(target_os = "macos")]
    let flag = libc::RENAME_SWAP;
    #[cfg(not(target_os = "macos"))]
    let flag = libc::RENAME_EXCHANGE;
    rename_flags(dir, a, b, flag)
}

/// Renames `from` to `to` in one folder only while `to` doesn't exist.
pub fn rename_new(dir: &File, from: &CStr, to: &CStr) -> io::Result<()> {
    #[cfg(target_os = "macos")]
    let flag = libc::RENAME_EXCL;
    #[cfg(not(target_os = "macos"))]
    let flag = libc::RENAME_NOREPLACE;
    rename_flags(dir, from, to, flag)
}

/// macOS `renameatx_np`; Linux `renameat2` through the system call (musl has
/// no wrapper for it).
fn rename_flags(dir: &File, from: &CStr, to: &CStr, flag: libc::c_uint) -> io::Result<()> {
    let fd = dir.as_raw_fd();
    #[cfg(target_os = "macos")]
    let done = unsafe { libc::renameatx_np(fd, from.as_ptr(), fd, to.as_ptr(), flag) };
    #[cfg(not(target_os = "macos"))]
    let done = unsafe {
        libc::syscall(
            libc::SYS_renameat2,
            fd,
            from.as_ptr(),
            fd,
            to.as_ptr(),
            flag,
        ) as libc::c_int
    };
    if done != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn git_is_absolute() {
        assert!(git().is_absolute());
    }

    #[test]
    fn resident_is_known() {
        assert!(resident().is_some_and(|bytes| bytes > 0));
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn parent_reads_past_the_command_name() {
        let me = std::process::id() as i32;
        assert_eq!(parent_of(me), Some(unsafe { libc::getppid() }));
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn scan_and_children_agree() {
        let mut shell = std::process::Command::new("sh")
            .args(["-c", "sleep 30 & sleep 30 & wait"])
            .spawn()
            .unwrap();
        let pid = shell.id() as i32;
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        while children(pid, 64).len() < 2 && std::time::Instant::now() < deadline {
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        let mut scanned = scan_parents(pid);
        scanned.sort_unstable();
        assert_eq!(children(pid, 64), scanned);
        assert_eq!(scanned.len(), 2);
        unsafe { libc::kill(-pid, libc::SIGKILL) };
        let _ = shell.kill();
        let _ = shell.wait();
        for child in scanned {
            unsafe { libc::kill(child, libc::SIGKILL) };
        }
    }
}
