//! Unix pseudo-terminals for task supervisors, setup commands and login shells.

use std::{
    fs::File,
    io::{self, Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd, RawFd},
        unix::process::CommandExt,
    },
    process::{Child, Command, ExitStatus},
    ptr,
};

pub struct Pair {
    pub slave: Slave,
    pub master: Master,
}

pub struct Slave(File);

pub struct Master {
    file: File,
    writer_taken: bool,
}

pub fn open(rows: u16, cols: u16) -> io::Result<Pair> {
    let mut master = -1;
    let mut slave = -1;
    let mut size = window_size(rows, cols);
    // Darwin takes a mutable winsize, Linux a const winsize.
    #[allow(clippy::unnecessary_mut_passed)]
    let result = unsafe {
        libc::openpty(
            &mut master,
            &mut slave,
            ptr::null_mut(),
            ptr::null_mut(),
            &mut size,
        )
    };
    if result < 0 {
        return Err(io::Error::last_os_error());
    }
    let master = unsafe { File::from_raw_fd(master) };
    let slave = unsafe { File::from_raw_fd(slave) };
    crate::descriptors::close_on_exec(master.as_raw_fd())?;
    crate::descriptors::close_on_exec(slave.as_raw_fd())?;
    Ok(Pair {
        slave: Slave(slave),
        master: Master {
            file: master,
            writer_taken: false,
        },
    })
}

fn window_size(rows: u16, cols: u16) -> libc::winsize {
    libc::winsize {
        ws_row: rows,
        ws_col: cols,
        ws_xpixel: 0,
        ws_ypixel: 0,
    }
}

impl Slave {
    pub fn spawn(&self, mut command: Command) -> io::Result<Child> {
        command
            .stdin(self.0.try_clone()?)
            .stdout(self.0.try_clone()?)
            .stderr(self.0.try_clone()?);
        let mut descriptors = crate::descriptors::Table::prepare()?;
        // Command wires the slave to fd 0 before calling this hook. Use only
        // syscalls and storage prepared before fork.
        unsafe {
            command.pre_exec(move || {
                reset_signals()?;
                if libc::setsid() < 0 || libc::ioctl(0, libc::TIOCSCTTY as _, 0) < 0 {
                    return Err(io::Error::last_os_error());
                }
                descriptors.close_on_exec()
            });
        }
        command.spawn()
    }
}

fn reset_signals() -> io::Result<()> {
    let mut action: libc::sigaction = unsafe { std::mem::zeroed() };
    action.sa_sigaction = libc::SIG_DFL;
    unsafe { libc::sigemptyset(&mut action.sa_mask) };
    for signal in [
        libc::SIGCHLD,
        libc::SIGHUP,
        libc::SIGINT,
        libc::SIGQUIT,
        libc::SIGTERM,
        libc::SIGALRM,
    ] {
        if unsafe { libc::sigaction(signal, &action, ptr::null_mut()) } < 0 {
            return Err(io::Error::last_os_error());
        }
    }
    if unsafe { libc::sigprocmask(libc::SIG_SETMASK, &action.sa_mask, ptr::null_mut()) } < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

impl Master {
    pub fn reader(&self) -> io::Result<Reader> {
        self.file.try_clone().map(Reader)
    }

    pub fn writer(&mut self) -> io::Result<Writer> {
        if self.writer_taken {
            return Err(io::Error::other("terminal writer was already taken"));
        }
        let file = self.file.try_clone()?;
        self.writer_taken = true;
        Ok(Writer(file))
    }

    pub fn resize(&self, rows: u16, cols: u16) -> io::Result<()> {
        let size = window_size(rows, cols);
        if unsafe { libc::ioctl(self.as_raw_fd(), libc::TIOCSWINSZ as _, &size) } < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    pub fn foreground_group(&self) -> Option<libc::pid_t> {
        let pid = unsafe { libc::tcgetpgrp(self.as_raw_fd()) };
        (pid > 0).then_some(pid)
    }
}

impl AsRawFd for Master {
    fn as_raw_fd(&self) -> RawFd {
        self.file.as_raw_fd()
    }
}

pub struct Reader(File);

impl Read for Reader {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        match self.0.read(buffer) {
            Err(error) if error.raw_os_error() == Some(libc::EIO) => Ok(0),
            result => result,
        }
    }
}

pub struct Writer(File);

impl Write for Writer {
    fn write(&mut self, buffer: &[u8]) -> io::Result<usize> {
        self.0.write(buffer)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.0.flush()
    }
}

impl Drop for Writer {
    fn drop(&mut self) {
        let mut settings = std::mem::MaybeUninit::<libc::termios>::uninit();
        if unsafe { libc::tcgetattr(self.0.as_raw_fd(), settings.as_mut_ptr()) } == 0 {
            let eof = unsafe { settings.assume_init() }.c_cc[libc::VEOF];
            if eof != 0 {
                let _ = self.0.write_all(&[b'\n', eof]);
            }
        }
    }
}

pub fn exit_code(status: ExitStatus) -> u32 {
    status.code().unwrap_or(1) as u32
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    #[test]
    fn child_has_a_controlling_terminal_without_extra_descriptors_and_reads_eof() {
        let mut pair = open(30, 100).unwrap();
        let outside = File::open("/dev/null").unwrap();
        let inherited = unsafe { libc::fcntl(outside.as_raw_fd(), libc::F_DUPFD, 100) };
        assert!(inherited >= 100);
        let inherited = unsafe { File::from_raw_fd(inherited) };

        let mut command = Command::new("/bin/sh");
        command.args([
            "-c",
            "test -t 0 && test -t 1 && test -t 2 &&              test -c /dev/tty && (: </dev/tty) &&              test ! -e /dev/fd/\"$1\" && cat >/dev/null",
            "pty-fixture",
            &inherited.as_raw_fd().to_string(),
        ]);
        let mut child = pair.slave.spawn(command).unwrap();
        drop(pair.slave);
        // Darwin can hold the exiting child until its last output is read.
        let mut reader = pair.master.reader().unwrap();
        let drain = std::thread::spawn(move || io::copy(&mut reader, &mut io::sink()));
        let mut writer = pair.master.writer().unwrap();
        writer.write_all(b"fixture\n").unwrap();
        drop(writer);

        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            if let Some(status) = child.try_wait().unwrap() {
                assert!(status.success(), "{status}");
                break;
            }
            if Instant::now() >= deadline {
                child.kill().unwrap();
                child.wait().unwrap();
                panic!("terminal child did not receive EOF");
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        drain.join().unwrap().unwrap();
    }
}
