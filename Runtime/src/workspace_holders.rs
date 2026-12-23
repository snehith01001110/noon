//! PL13 (review): the processes still using a folder: their working folder, a file they
//! hold open, their program or a file they mapped (a library) is inside it. Automatic freeing refuses a workspace any
//! process uses (a terminal `cd`'d into it, a dev server, an editor holding a file),
//! where a user's own cleanup asks them to close those instead. Only processes this
//! account may inspect are seen; the runtime itself is left out, and so are the
//! system's own readers, which only index, scan or back up what they read
//! (`SYSTEM_READERS`): Spotlight reads every new file in a workspace. NL3: Noon's own
//! helpers and the `git` it runs itself are left out too (`noons_own`): Noon never
//! tells the user to quit something of its own.

/// Processes that read files only to index, scan or back them up.
const SYSTEM_READERS: &[&str] = &[
    "mdworker",
    "mdworker_shared",
    "mds",
    "mds_stores",
    "mdsync",
    "corespotlightd",
    "fseventsd",
    "backupd",
    "revisiond",
    "quicklookd",
    "QuickLookUIService",
    "com.apple.quicklook.ThumbnailsAgent",
    "XprotectService",
    "syspolicyd",
    "tracker-miner-fs",
    "tracker-miner-fs-3",
    "baloo_file",
];

use std::path::{Path, PathBuf};

/// Whether `name` is one of them. Linux cuts a process's name to 15 bytes.
fn system_reader(name: &str) -> bool {
    SYSTEM_READERS.contains(&name)
        || cfg!(target_os = "linux")
            && name.len() == 15
            && SYSTEM_READERS.iter().any(|reader| reader.starts_with(name))
}

/// Up to `limit` processes using `folder`, as `(pid, name)`. An error when the
/// folder or the process list can't be read: "nobody" is never a guess.
pub fn using(folder: &Path, limit: usize) -> anyhow::Result<Vec<(u32, String)>> {
    let me = std::process::id();
    let mine = name_of(me);
    let program = program_of(me);
    search(folder, limit, false, &|pid, name| {
        noons_own(pid, name, me, &mine)
            || name == mine && program.is_some() && {
                program_of(pid) == program
                    && first_argument(pid).is_some_and(|a| AGENTS_HELPERS.contains(&a.as_str()))
            }
    })
}

/// What an agent runs of this runtime's program: they hold nothing in a workspace. A
/// `serve` there is somebody's own runtime, with its data.
const AGENTS_HELPERS: &[&str] = &["mcp", "claude-event", "codex-event"];

/// A process this runtime runs for its own work (an indexer, a `git`): only its own
/// program and `git` stand between them. One an agent or a shell runs isn't: that
/// program stands between them.
fn noons_own(pid: u32, name: &str, me: u32, mine: &str) -> bool {
    let git = |name: &str| name == "git" || name.starts_with("git-");
    if name != mine && !git(name) {
        return false;
    }
    let mut at = pid as i32;
    for _ in 0..16 {
        let Some(parent) = crate::platform::parent_of(at).filter(|p| *p > 1) else {
            return false;
        };
        if parent as u32 == me {
            return true;
        }
        let name = name_of(parent as u32);
        if name != mine && !git(&name) {
            return false;
        }
        at = parent;
    }
    false
}

/// As `using`, among this account's processes only (ST10: the Stop record's
/// search on a shared host skips everyone else's before reading anything).
pub fn using_own(folder: &Path, limit: usize) -> Vec<(u32, String)> {
    search(folder, limit, true, &|_, _| false).unwrap_or_default()
}

fn search(
    folder: &Path,
    limit: usize,
    own: bool,
    skip: &dyn Fn(u32, &str) -> bool,
) -> anyhow::Result<Vec<(u32, String)>> {
    let folder = folder.canonicalize()?;
    let me = std::process::id();
    let all = pids();
    // A list this process isn't in is no list of the processes running.
    anyhow::ensure!(
        all.contains(&me),
        "the running processes couldn't be listed"
    );
    let mut found = Vec::new();
    for pid in all {
        if pid == me || pid == 0 {
            continue;
        }
        #[cfg(not(target_os = "macos"))]
        if own && !crate::platform::owned(pid) {
            continue;
        }
        let inside = |path: &PathBuf| path.starts_with(&folder);
        // What only runs from there is no reason for Stop to end it.
        if paths_of(pid).iter().any(inside)
            || !own && (program_of(pid).iter().any(inside) || mapped_of(pid).iter().any(inside))
        {
            let name = name_of(pid);
            if system_reader(&name) || skip(pid, &name) {
                continue;
            }
            found.push((pid, name));
            if found.len() >= limit {
                break;
            }
        }
    }
    Ok(found)
}

#[cfg(target_os = "macos")]
fn pids() -> Vec<u32> {
    let count = unsafe { libc::proc_listallpids(std::ptr::null_mut(), 0) };
    if count <= 0 {
        return Vec::new();
    }
    // Room for those started meanwhile: a full buffer would leave some out.
    let mut buffer = vec![0i32; count as usize * 2 + 64];
    let bytes = (buffer.len() * std::mem::size_of::<i32>()) as i32;
    let read = unsafe { libc::proc_listallpids(buffer.as_mut_ptr().cast(), bytes) };
    buffer.truncate(read.max(0) as usize);
    buffer
        .into_iter()
        .filter(|p| *p > 0)
        .map(|p| p as u32)
        .collect()
}

#[cfg(target_os = "macos")]
fn path_of(info: &libc::vnode_info_path) -> Option<PathBuf> {
    use std::os::unix::ffi::OsStrExt;
    let bytes: &[u8] = unsafe {
        std::slice::from_raw_parts(
            info.vip_path.as_ptr().cast::<u8>(),
            std::mem::size_of_val(&info.vip_path),
        )
    };
    let end = bytes.iter().position(|b| *b == 0).unwrap_or(bytes.len());
    (end > 0).then(|| PathBuf::from(std::ffi::OsStr::from_bytes(&bytes[..end])))
}

/// `struct proc_fileinfo` and `struct vnode_fdinfowithpath` from `<sys/proc_info.h>`
/// (not in the libc crate).
#[cfg(target_os = "macos")]
#[repr(C)]
struct ProcFileInfo {
    fi_openflags: u32,
    fi_status: u32,
    fi_offset: i64,
    fi_type: i32,
    fi_guardflags: u32,
}
#[cfg(target_os = "macos")]
#[repr(C)]
struct VnodeFdInfoWithPath {
    pfi: ProcFileInfo,
    pvip: libc::vnode_info_path,
}
#[cfg(target_os = "macos")]
const PROC_PIDFDVNODEPATHINFO: i32 = 2;

/// A process's working folder (PL22), if this account may read it.
pub fn cwd(pid: u32) -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        let mut info: libc::proc_vnodepathinfo = unsafe { std::mem::zeroed() };
        let size = std::mem::size_of::<libc::proc_vnodepathinfo>() as i32;
        let read = unsafe {
            libc::proc_pidinfo(
                pid as i32,
                libc::PROC_PIDVNODEPATHINFO,
                0,
                (&mut info as *mut libc::proc_vnodepathinfo).cast(),
                size,
            )
        };
        (read == size).then(|| path_of(&info.pvi_cdir)).flatten()
    }
    #[cfg(not(target_os = "macos"))]
    {
        std::fs::read_link(format!("/proc/{pid}/cwd")).ok()
    }
}

/// The file a process runs.
fn program_of(pid: u32) -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    let path = {
        use std::os::unix::ffi::OsStrExt;
        let mut path = [0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
        let read =
            unsafe { libc::proc_pidpath(pid as i32, path.as_mut_ptr().cast(), path.len() as u32) };
        PathBuf::from(std::ffi::OsStr::from_bytes(
            path.get(..usize::try_from(read).ok().filter(|n| *n > 0)?)?,
        ))
    };
    #[cfg(not(target_os = "macos"))]
    let path = std::fs::read_link(format!("/proc/{pid}/exe")).ok()?;
    path.canonicalize().ok()
}

/// The first argument a process was started with.
#[cfg(target_os = "macos")]
fn first_argument(pid: u32) -> Option<String> {
    let mut name = [libc::CTL_KERN, libc::KERN_PROCARGS2, pid as i32];
    let mut bytes = vec![0u8; 1024 * 1024];
    let mut size = bytes.len();
    let failed = unsafe {
        libc::sysctl(
            name.as_mut_ptr(),
            name.len() as u32,
            bytes.as_mut_ptr().cast(),
            &mut size,
            std::ptr::null_mut(),
            0,
        )
    } != 0;
    bytes.truncate(size);
    if failed || bytes.len() < 4 || i32::from_ne_bytes(bytes[..4].try_into().ok()?) < 2 {
        return None;
    }
    // The count, the program's path, zeros, then each argument with a zero after it.
    let rest = &bytes[4..];
    let rest = &rest[rest.iter().position(|b| *b == 0)?..];
    let rest = &rest[rest.iter().position(|b| *b != 0)?..];
    let argument = rest.split(|b| *b == 0).nth(1)?;
    Some(String::from_utf8_lossy(argument).into_owned())
}
#[cfg(not(target_os = "macos"))]
fn first_argument(pid: u32) -> Option<String> {
    let bytes = std::fs::read(format!("/proc/{pid}/cmdline")).ok()?;
    let argument = bytes.split(|b| *b == 0).nth(1)?;
    Some(String::from_utf8_lossy(argument).into_owned())
}

/// A process's name (PL22).
pub fn name(pid: u32) -> String {
    name_of(pid)
}

#[cfg(target_os = "macos")]
fn paths_of(pid: u32) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let pid = pid as i32;
    let mut cwd: libc::proc_vnodepathinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_vnodepathinfo>() as i32;
    let read = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDVNODEPATHINFO,
            0,
            (&mut cwd as *mut libc::proc_vnodepathinfo).cast(),
            size,
        )
    };
    if read == size {
        out.extend(path_of(&cwd.pvi_cdir));
    }
    let needed =
        unsafe { libc::proc_pidinfo(pid, libc::PROC_PIDLISTFDS, 0, std::ptr::null_mut(), 0) };
    if needed <= 0 {
        return out;
    }
    let entry = std::mem::size_of::<libc::proc_fdinfo>();
    let mut fds: Vec<libc::proc_fdinfo> = Vec::with_capacity(needed as usize / entry + 32);
    let capacity = (fds.capacity() * entry) as i32;
    let read = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDLISTFDS,
            0,
            fds.as_mut_ptr().cast(),
            capacity,
        )
    };
    if read <= 0 {
        return out;
    }
    unsafe { fds.set_len(read as usize / entry) };
    for fd in fds
        .iter()
        .filter(|f| f.proc_fdtype == libc::PROX_FDTYPE_VNODE as u32)
    {
        let mut info: VnodeFdInfoWithPath = unsafe { std::mem::zeroed() };
        let size = std::mem::size_of::<VnodeFdInfoWithPath>() as i32;
        let read = unsafe {
            libc::proc_pidfdinfo(
                pid,
                fd.proc_fd,
                PROC_PIDFDVNODEPATHINFO,
                (&mut info as *mut VnodeFdInfoWithPath).cast(),
                size,
            )
        };
        if read == size {
            out.extend(path_of(&info.pvip));
        }
    }
    out
}

/// The files a process mapped: its program's libraries, above all. From
/// `<sys/proc_info.h>` (not in the libc crate).
#[cfg(target_os = "macos")]
fn mapped_of(pid: u32) -> Vec<PathBuf> {
    #[repr(C)]
    struct RegionWithPath {
        /// Up to its address: protections, offset, tags and page counts.
        about: [u64; 10],
        address: u64,
        size: u64,
        path: libc::vnode_info_path,
    }
    /// The next region that maps a file.
    const PROC_PIDREGIONPATHINFO2: i32 = 22;
    let mut out: Vec<PathBuf> = Vec::new();
    let mut at = 0u64;
    let size = std::mem::size_of::<RegionWithPath>() as i32;
    loop {
        let mut region: RegionWithPath = unsafe { std::mem::zeroed() };
        let read = unsafe {
            libc::proc_pidinfo(
                pid as i32,
                PROC_PIDREGIONPATHINFO2,
                at,
                (&mut region as *mut RegionWithPath).cast(),
                size,
            )
        };
        let next = region.address.saturating_add(region.size);
        if read != size || next <= at {
            return out;
        }
        at = next;
        if let Some(path) = path_of(&region.path).filter(|path| out.last() != Some(path)) {
            out.push(path);
        }
    }
}
#[cfg(not(target_os = "macos"))]
fn mapped_of(pid: u32) -> Vec<PathBuf> {
    use std::os::unix::ffi::OsStrExt;
    let maps = std::fs::read(format!("/proc/{pid}/maps")).unwrap_or_default();
    let mut out: Vec<PathBuf> = Vec::new();
    for line in maps.split(|b| *b == b'\n') {
        let Some(at) = line.iter().position(|b| *b == b'/') else {
            continue;
        };
        let path = Path::new(std::ffi::OsStr::from_bytes(&line[at..]));
        if out.last().is_none_or(|last| last != path) {
            out.push(path.to_owned());
        }
    }
    out
}

#[cfg(target_os = "macos")]
fn name_of(pid: u32) -> String {
    let mut name = [0u8; 256];
    let read = unsafe { libc::proc_name(pid as i32, name.as_mut_ptr().cast(), name.len() as u32) };
    String::from_utf8_lossy(&name[..read.max(0) as usize]).into_owned()
}

#[cfg(not(target_os = "macos"))]
fn pids() -> Vec<u32> {
    std::fs::read_dir("/proc")
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| e.file_name().to_str()?.parse().ok())
        .collect()
}

#[cfg(not(target_os = "macos"))]
fn paths_of(pid: u32) -> Vec<PathBuf> {
    let base = PathBuf::from(format!("/proc/{pid}"));
    let mut out: Vec<PathBuf> = std::fs::read_link(base.join("cwd")).into_iter().collect();
    for fd in std::fs::read_dir(base.join("fd"))
        .into_iter()
        .flatten()
        .flatten()
    {
        if let Ok(target) = std::fs::read_link(fd.path()) {
            if target.is_absolute() {
                out.push(target);
            }
        }
    }
    out
}

#[cfg(not(target_os = "macos"))]
fn name_of(pid: u32) -> String {
    std::fs::read_to_string(format!("/proc/{pid}/comm"))
        .map(|s| s.trim().to_owned())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    #[test]
    fn a_git_this_process_runs_itself_isnt_seen_and_a_shells_is() {
        let root = tempfile::tempdir().unwrap();
        let folder = root.path().join("w");
        let git = crate::platform::git();
        let made = Command::new(git).args(["init", "-q"]).arg(&folder).status();
        assert!(made.unwrap().success());
        let reader = |command: &mut Command| {
            command
                .stdin(std::process::Stdio::piped())
                .current_dir(root.path())
                .spawn()
                .unwrap()
        };
        let mut own = reader(
            Command::new(git)
                .arg("-C")
                .arg(&folder)
                .args(["cat-file", "--batch"]),
        );
        let script = "\"$1\" -C \"$2\" cat-file --batch; :";
        let mut shell = reader(
            Command::new("/bin/sh")
                .args(["-c", script, "sh"])
                .arg(git)
                .arg(&folder),
        );
        let inside = |pid: u32| {
            let folder = folder.canonicalize().unwrap();
            cwd(pid).is_some_and(|cwd| cwd.starts_with(folder))
        };
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        let mut seen = Vec::new();
        while std::time::Instant::now() < deadline && !(inside(own.id()) && seen.len() == 1) {
            seen = using(&folder, 8).unwrap();
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        assert!(inside(own.id()));
        assert_eq!(seen.len(), 1, "{seen:?}");
        assert!(seen[0].0 != own.id() && seen[0].1.starts_with("git"));
        drop((own.stdin.take(), shell.stdin.take()));
        let _ = (own.wait(), shell.wait());
    }

    #[test]
    fn a_processs_program_and_first_argument_are_read() {
        let mut sleep = Command::new("/bin/sleep").arg("30").spawn().unwrap();
        assert_eq!(
            program_of(sleep.id()),
            Path::new("/bin/sleep").canonicalize().ok()
        );
        assert_eq!(first_argument(sleep.id()).as_deref(), Some("30"));
        sleep.kill().unwrap();
        sleep.wait().unwrap();
        assert_eq!(program_of(sleep.id()), None);
    }

    #[test]
    #[ignore = "a program for the next test"]
    fn waits_for_the_end_of_its_input() {
        let _ = std::io::copy(&mut std::io::stdin(), &mut std::io::sink());
    }

    #[test]
    fn a_process_in_the_folder_or_holding_a_file_there_is_seen() {
        let root = tempfile::tempdir().unwrap();
        let folder = root.path().join("w");
        std::fs::create_dir(&folder).unwrap();
        std::fs::write(folder.join("held.txt"), "x").unwrap();
        assert!(using(&folder, 8).unwrap().is_empty(), "nobody yet");
        // Its working folder there.
        let mut inside = Command::new("/bin/sleep")
            .arg("30")
            .current_dir(&folder)
            .spawn()
            .unwrap();
        // A file held open there, working elsewhere.
        let mut holder = Command::new("/bin/sh")
            .args(["-c", "exec 3<\"$1\"; exec sleep 30", "sh"])
            .arg(folder.join("held.txt"))
            .current_dir(root.path())
            .spawn()
            .unwrap();
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        let mut seen = Vec::new();
        while std::time::Instant::now() < deadline {
            seen = using(&folder, 8)
                .unwrap()
                .into_iter()
                .map(|(p, _)| p)
                .collect::<Vec<_>>();
            if seen.contains(&inside.id()) && seen.contains(&holder.id()) {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        assert!(seen.contains(&inside.id()), "{seen:?}");
        assert!(seen.contains(&holder.id()), "{seen:?}");
        // Its program there, or a file it mapped, and nothing else.
        let program = folder.join("server");
        std::fs::copy(std::env::current_exe().unwrap(), &program).unwrap();
        let waiting = "workspace_holders::tests::waits_for_the_end_of_its_input";
        let mut running = Command::new(&program)
            .args(["--ignored", "--exact", waiting])
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::null())
            .current_dir("/")
            .spawn()
            .unwrap();
        let mapped = std::fs::File::open(folder.join("held.txt")).unwrap();
        let at = unsafe {
            use std::os::fd::AsRawFd;
            let (read, private) = (libc::PROT_READ, libc::MAP_PRIVATE);
            libc::mmap(
                std::ptr::null_mut(),
                1,
                read,
                private,
                mapped.as_raw_fd(),
                0,
            )
        };
        drop(mapped);
        let there = folder.canonicalize().unwrap().join("held.txt");
        assert!(mapped_of(std::process::id()).contains(&there));
        unsafe { libc::munmap(at, 1) };
        while !seen.contains(&running.id()) && std::time::Instant::now() < deadline {
            seen = using(&folder, 8).unwrap().iter().map(|p| p.0).collect();
        }
        assert!(seen.contains(&running.id()), "{seen:?}");
        assert!(!using_own(&folder, 8).iter().any(|p| p.0 == running.id()));
        running.kill().unwrap();
        running.wait().unwrap();
        // A sibling folder with a shared prefix isn't this one.
        std::fs::create_dir(root.path().join("w2")).unwrap();
        assert!(using(&root.path().join("w2"), 8).unwrap().is_empty());
        inside.kill().unwrap();
        holder.kill().unwrap();
        let _ = (inside.wait(), holder.wait());
        // A folder that can't be read isn't one nobody uses.
        assert!(using(&root.path().join("gone"), 8).is_err());
        assert!(system_reader("mds_stores") && !system_reader("node"));
        #[cfg(target_os = "linux")]
        assert!(system_reader("tracker-miner-f"));
        assert!(using(&folder, 8).unwrap().is_empty());
    }
}
