//! What a child process inherits: its standard input, output and error, nothing
//! else (#240). macOS makes a pipe first and marks it close-on-exec after, so a
//! child another thread starts in between gets both ends. If that child lives
//! on, the pipe's reader never sees its end: a finished `git`'s output, held by
//! the indexer, hung an inspection and then the shutdown.
use std::io;
use std::os::fd::RawFd;
use std::os::unix::process::CommandExt;
use std::process::{Child, Command};
#[cfg(target_os = "macos")]
use std::{
    mem::{size_of, size_of_val},
    ptr,
};

/// Starts `command` with its standard descriptors alone. For every child that can
/// outlive the call that starts it, or that runs the user's own programs (a
/// hook, a credential helper, a profile), which can leave one behind.
pub fn spawn(command: &mut Command) -> io::Result<Child> {
    let mut table = Table::prepare()?;
    // Only system calls, and storage made before the fork.
    unsafe {
        command.pre_exec(move || table.close_on_exec());
    }
    command.spawn()
}

/// The descriptors of a forked child, marked close-on-exec rather than closed:
/// `Command` reports a failed exec through a pipe of its own.
#[cfg(target_os = "macos")]
pub(crate) struct Table(Vec<libc::proc_fdinfo>);

#[cfg(target_os = "macos")]
impl Table {
    pub(crate) fn prepare() -> io::Result<Self> {
        let needed = unsafe {
            libc::proc_pidinfo(libc::getpid(), libc::PROC_PIDLISTFDS, 0, ptr::null_mut(), 0)
        };
        if needed <= 0 {
            return Err(io::Error::last_os_error());
        }
        let capacity = needed as usize / size_of::<libc::proc_fdinfo>() + 256;
        Ok(Self(vec![unsafe { std::mem::zeroed() }; capacity]))
    }

    pub(crate) fn close_on_exec(&mut self) -> io::Result<()> {
        let capacity = size_of_val(self.0.as_slice()) as i32;
        let bytes = unsafe {
            libc::proc_pidinfo(
                libc::getpid(),
                libc::PROC_PIDLISTFDS,
                0,
                self.0.as_mut_ptr().cast(),
                capacity,
            )
        };
        if bytes <= 0 {
            return Err(io::Error::last_os_error());
        }
        if bytes >= capacity {
            return Err(io::Error::from_raw_os_error(libc::EMFILE));
        }
        for entry in &self.0[..bytes as usize / size_of::<libc::proc_fdinfo>()] {
            if entry.proc_fd > 2 {
                close_on_exec(entry.proc_fd)?;
            }
        }
        Ok(())
    }
}

#[cfg(target_os = "linux")]
pub(crate) struct Table(RawFd);

#[cfg(target_os = "linux")]
impl Table {
    pub(crate) fn prepare() -> io::Result<Self> {
        let mut limits = std::mem::MaybeUninit::<libc::rlimit>::uninit();
        if unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, limits.as_mut_ptr()) } != 0 {
            return Err(io::Error::last_os_error());
        }
        let hard_limit = unsafe { limits.assume_init() }.rlim_max;
        Ok(Self(hard_limit.min(RawFd::MAX as libc::rlim_t) as RawFd))
    }

    pub(crate) fn close_on_exec(&mut self) -> io::Result<()> {
        let result = unsafe {
            libc::syscall(
                libc::SYS_close_range,
                3 as libc::c_uint,
                libc::c_uint::MAX,
                libc::CLOSE_RANGE_CLOEXEC,
            )
        };
        if result == 0 {
            return Ok(());
        }
        // Older kernels and some container policies lack close_range.
        for fd in 3..self.0 {
            if let Err(error) = close_on_exec(fd) {
                if error.raw_os_error() != Some(libc::EBADF) {
                    return Err(error);
                }
            }
        }
        Ok(())
    }
}

pub(crate) fn close_on_exec(fd: RawFd) -> io::Result<()> {
    if unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs::File;
    use std::os::fd::{AsRawFd, FromRawFd};

    #[test]
    fn a_child_has_its_standard_descriptors_alone() {
        let null = File::open("/dev/null").unwrap();
        // Not close-on-exec, like a pipe another thread has just made.
        let stray = unsafe { libc::fcntl(null.as_raw_fd(), libc::F_DUPFD, 100) };
        assert!(stray >= 100);
        let _stray = unsafe { File::from_raw_fd(stray) };
        let has = |guarded: bool| {
            let mut command = Command::new("/bin/sh");
            command.args(["-c", "test -e /dev/fd/$1 && test -e /dev/fd/2", "sh"]);
            command.arg(stray.to_string());
            let child = if guarded {
                spawn(&mut command)
            } else {
                command.spawn()
            };
            child.unwrap().wait().unwrap().success()
        };
        assert!(has(false), "the fixture's descriptor isn't inherited");
        assert!(!has(true));
        let missing = spawn(&mut Command::new("/nonexistent/program"));
        assert_eq!(missing.unwrap_err().kind(), io::ErrorKind::NotFound);
    }
}
