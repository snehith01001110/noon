//! The user's login shell environment for agents (RG1). An app opened from the
//! Finder has a minimal environment, so nothing a user's `.zprofile` or
//! `.zshrc` sets (API keys, proxies, PATH folders from pnpm, fnm, mise, pyenv…)
//! would reach an agent. The runtime runs the login shell once, interactive
//! and login as Terminal does (as VS Code does too), reads its environment,
//! and gives it to agents and to the agent check. A shell that fails, hangs
//! past the deadline or prints no environment leaves today's environment.
use std::{
    ffi::{CStr, OsString},
    io::Read,
    os::unix::{ffi::OsStringExt, process::CommandExt},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{mpsc, Condvar, Mutex, OnceLock},
    time::{Duration, Instant},
};

/// How long the shell may take before agents start without it.
const DEADLINE: Duration = Duration::from_secs(5);
/// The most environment taken from the shell.
const LIMIT: usize = 256 * 1024;
/// The shell's own bookkeeping and the terminal Atlas gives each agent; Atlas's
/// variables (`ATLAS_*`, Git tracing) are always its own.
const DROPPED: [&str; 10] = [
    "PWD",
    "OLDPWD",
    "SHLVL",
    "_",
    "TERM",
    "TERM_PROGRAM",
    "TERM_PROGRAM_VERSION",
    "TERM_SESSION_ID",
    "COLUMNS",
    "LINES",
];

type Environment = Vec<(String, String)>;
#[derive(Default)]
struct State {
    started: bool,
    done: bool,
    environment: Option<Environment>,
}
fn shared() -> &'static (Mutex<State>, Condvar) {
    static STATE: OnceLock<(Mutex<State>, Condvar)> = OnceLock::new();
    STATE.get_or_init(Default::default)
}

/// Starts reading the login shell's environment in the background, once; the
/// runtime serves meanwhile.
pub fn start() {
    let (lock, _) = shared();
    let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
    if state.started {
        return;
    }
    state.started = true;
    drop(state);
    std::thread::spawn(|| {
        let environment = resolve().map(|shell| {
            merge(
                shell,
                std::env::var_os("PATH").unwrap_or_default().into_vec(),
            )
        });
        let (lock, ready) = shared();
        let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
        state.environment = environment;
        state.done = true;
        ready.notify_all();
    });
}

/// The environment agents start with, added over the runtime's own: the login
/// shell's, PATH first from the shell then the runtime's other folders. None
/// when the shell gave none, or in a process that never started reading it
/// (a supervisor, a hook helper, a unit test): only `serve` runs the shell.
/// Waits for it, at most the shell's deadline; callers with a deadline of
/// their own call this before starting it.
pub fn environment() -> Option<Environment> {
    let (lock, ready) = shared();
    let until = Instant::now() + DEADLINE + Duration::from_secs(1);
    let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
    if !state.started {
        return None;
    }
    while !state.done {
        let now = Instant::now();
        if now >= until {
            return None;
        }
        state = ready
            .wait_timeout(state, until - now)
            .unwrap_or_else(|e| e.into_inner())
            .0;
    }
    state.environment.clone()
}

/// Whether the login environment is settled (read, failed or past its
/// deadline), or never being read in this process. Never waits (SP6).
pub fn ready() -> bool {
    let (lock, _) = shared();
    let state = lock.lock().unwrap_or_else(|e| e.into_inner());
    state.done || !state.started
}

/// The PATH agents are found and started with.
pub fn path() -> OsString {
    path_from(environment())
}

/// SP6: the PATH at hand, never waiting: the login shell's once read, the
/// runtime's own meanwhile; and whether the login shell is still being read.
pub fn path_now() -> (OsString, bool) {
    let (lock, _) = shared();
    let state = lock.lock().unwrap_or_else(|e| e.into_inner());
    let pending = state.started && !state.done;
    let environment = if state.done {
        state.environment.clone()
    } else {
        None
    };
    drop(state);
    (path_from(environment), pending)
}

fn path_from(environment: Option<Environment>) -> OsString {
    environment
        .and_then(|environment| {
            environment
                .into_iter()
                .find(|(name, _)| name == "PATH")
                .map(|(_, value)| OsString::from(value))
        })
        .or_else(|| std::env::var_os("PATH"))
        .unwrap_or_default()
}

/// Gives `command` the login environment once it has been read (the agent
/// check's probes), never waiting: a probe's own deadline is already running.
pub fn apply(command: &mut Command) {
    let (lock, _) = shared();
    let state = lock.lock().unwrap_or_else(|e| e.into_inner());
    if !state.done {
        return;
    }
    for (name, value) in state.environment.iter().flatten() {
        command.env(name, value);
    }
}

/// The account's login shell (Users & Groups), else `$SHELL`, else zsh.
pub(crate) fn login_shell() -> PathBuf {
    let mut record: libc::passwd = unsafe { std::mem::zeroed() };
    let mut buffer = vec![0 as libc::c_char; 16 * 1024];
    let mut found: *mut libc::passwd = std::ptr::null_mut();
    let from_account = unsafe {
        libc::getpwuid_r(
            libc::getuid(),
            &mut record,
            buffer.as_mut_ptr(),
            buffer.len(),
            &mut found,
        ) == 0
            && !found.is_null()
            && !record.pw_shell.is_null()
    }
    .then(|| {
        PathBuf::from(OsString::from_vec(
            unsafe { CStr::from_ptr(record.pw_shell) }
                .to_bytes()
                .to_vec(),
        ))
    });
    [from_account, std::env::var_os("SHELL").map(PathBuf::from)]
        .into_iter()
        .flatten()
        .find(|shell| shell.is_absolute() && shell.is_file())
        .unwrap_or_else(|| {
            // macOS always has zsh; a Linux host may not (SH0).
            let zsh = PathBuf::from("/bin/zsh");
            if zsh.is_file() {
                zsh
            } else {
                PathBuf::from("/bin/sh")
            }
        })
}

/// The shell's environment, between two marks so that whatever the profile
/// prints is ignored. Runs in a session of its own, so an interactive shell
/// never takes a terminal; killed with everything it started only when it
/// overruns the deadline.
fn resolve() -> Option<Environment> {
    let shell = login_shell();
    let name = shell.file_name()?.to_string_lossy().into_owned();
    // csh and tcsh take `-l` only alone; they keep today's environment.
    if matches!(name.as_str(), "csh" | "tcsh") {
        return None;
    }
    let mark = format!("__ATLAS_ENVIRONMENT_{}__", uuid::Uuid::new_v4().simple());
    // The mark's own variable stays out of the listing.
    let script = r#"printf '%s' "$ATLAS_ENVIRONMENT_MARK"; /usr/bin/env -0 -u ATLAS_ENVIRONMENT_MARK; printf '%s' "$ATLAS_ENVIRONMENT_MARK""#;
    let mut command = Command::new(&shell);
    command
        .args(["-i", "-l", "-c", script])
        .env("ATLAS_ENVIRONMENT_MARK", &mark)
        // A profile can skip slow work: `[[ -n $ATLAS_RESOLVING_ENVIRONMENT ]]`.
        .env("ATLAS_RESOLVING_ENVIRONMENT", "1")
        .current_dir(std::env::var_os("HOME").map_or_else(|| PathBuf::from("/"), PathBuf::from))
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    unsafe {
        command.pre_exec(|| {
            if libc::setsid() < 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let started = Instant::now();
    let mut child = command.spawn().ok()?;
    let mut stdout = child.stdout.take()?;
    // A daemon the profile starts can hold the pipe open, so the reader isn't
    // joined: the output ends at the second mark.
    let (sender, chunks) = mpsc::channel::<Vec<u8>>();
    std::thread::spawn(move || {
        let mut buffer = [0u8; 16 * 1024];
        while let Ok(n) = stdout.read(&mut buffer) {
            if n == 0 || sender.send(buffer[..n].to_vec()).is_err() {
                break;
            }
        }
    });
    let mut output = Vec::new();
    let body = loop {
        if let Some(body) = between(&output, mark.as_bytes()) {
            break Some(body.to_vec());
        }
        let left = DEADLINE.saturating_sub(started.elapsed());
        match chunks.recv_timeout(left) {
            Ok(chunk) if output.len() + chunk.len() <= LIMIT * 2 => output.extend(chunk),
            _ => break None,
        }
    };
    let pid = child.id() as libc::pid_t;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Some(status),
            // Also when the output ended without marks: the shell is exiting.
            Ok(None) if started.elapsed() < DEADLINE => {
                std::thread::sleep(Duration::from_millis(10))
            }
            _ => break None,
        }
    };
    let Some(status) = status else {
        // Over the deadline: the shell and what it started, never anything else
        // (the group is the shell's own session).
        unsafe { libc::kill(-pid, libc::SIGKILL) };
        let _ = child.wait();
        diag!("login shell environment unavailable: {name} didn't finish within 5 s");
        return None;
    };
    if !status.success() {
        diag!("login shell environment unavailable: {name} exited with {status}");
        return None;
    }
    parse(&body?)
}

/// The bytes between the first and the last occurrence of `mark` (a value in
/// the environment can't end it early).
fn between<'a>(output: &'a [u8], mark: &[u8]) -> Option<&'a [u8]> {
    let start = output.windows(mark.len()).position(|w| w == mark)? + mark.len();
    let end = start
        + output[start..]
            .windows(mark.len())
            .rposition(|w| w == mark)?;
    Some(&output[start..end])
}

/// `env -0` output: NAME=VALUE records. Entries that aren't UTF-8 are skipped.
fn parse(body: &[u8]) -> Option<Environment> {
    if body.len() > LIMIT {
        return None;
    }
    let environment: Environment = body
        .split(|b| *b == 0)
        .filter_map(|record| {
            let record = std::str::from_utf8(record).ok()?;
            let (name, value) = record.split_once('=')?;
            (!name.is_empty()).then(|| (name.to_owned(), value.to_owned()))
        })
        .collect();
    environment
        .iter()
        .any(|(name, _)| name == "PATH")
        .then_some(environment)
}

/// The shell's environment without its bookkeeping, PATH extended by the
/// runtime's folders it lacks (where Atlas has always looked for agents).
fn merge(shell: Environment, runtime_path: Vec<u8>) -> Environment {
    let mut environment: Environment = shell
        .into_iter()
        .filter(|(name, _)| {
            !DROPPED.contains(&name.as_str())
                && !name.starts_with("ATLAS_")
                && !name.starts_with("GIT_TRACE2")
        })
        .collect();
    if let Some((_, path)) = environment.iter_mut().find(|(name, _)| name == "PATH") {
        let mut folders: Vec<String> = path.split(':').map(str::to_owned).collect();
        for folder in String::from_utf8_lossy(&runtime_path).split(':') {
            if !folder.is_empty()
                && Path::new(folder).is_absolute()
                && !folders.iter().any(|f| f == folder)
            {
                folders.push(folder.to_owned());
            }
        }
        *path = folders.join(":");
    }
    environment
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_environment_is_read_between_marks_and_merged() {
        let output = b"profile noise__M__PATH=/a:/b\0KEY=value=with=equals\0PWD=/x\0ATLAS_SESSION_ID=no\0TERM=dumb\0\xff=bad\0__M__trailing";
        // The listing is complete only once the last mark has arrived.
        assert_eq!(
            between(b"a__M__x=__M__\0y__M__", b"__M__"),
            Some(&b"x=__M__\0y"[..])
        );
        let body = between(output, b"__M__").unwrap();
        let environment = merge(parse(body).unwrap(), b"/b:/c:relative:/d".to_vec());
        assert_eq!(
            environment,
            vec![
                ("PATH".to_owned(), "/a:/b:/c:/d".to_owned()),
                ("KEY".to_owned(), "value=with=equals".to_owned()),
            ]
        );
        assert!(between(b"__M__ unfinished", b"__M__").is_none());
        assert!(
            parse(b"KEY=value\0").is_none(),
            "no PATH: not an environment"
        );
    }

    #[test]
    fn only_a_process_that_started_reading_waits_or_runs_the_shell() {
        // Unit tests, like supervisors and hook helpers, never call `start`.
        let begun = Instant::now();
        assert!(environment().is_none());
        let mut command = Command::new("/usr/bin/true");
        apply(&mut command);
        assert_eq!(command.get_envs().count(), 0);
        assert!(begun.elapsed() < Duration::from_millis(100));
    }
}
