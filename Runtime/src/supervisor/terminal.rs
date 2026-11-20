//! The supervisor's terminal side (TP4): the PTY's reader thread, and the
//! wake it and the control reader give the main loop, which waits for one of
//! them (at most a pass) rather than sleeping a fixed 10 ms: a key reaches the
//! agent, and its echo leaves, as soon as they arrive.
use std::fs::File;
use std::io::Read;
use std::os::fd::AsRawFd;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc};

/// Wakes the main loop; a wake already pending is enough.
#[derive(Clone)]
pub(super) struct Wake(mpsc::SyncSender<()>);

impl Wake {
    pub(super) fn new() -> (Self, mpsc::Receiver<()>) {
        let (sender, receiver) = mpsc::sync_channel(1);
        (Self(sender), receiver)
    }
    pub(super) fn wake(&self) {
        let _ = self.0.try_send(());
    }
}

pub(super) fn terminal_output(
    mut reader: Box<dyn Read + Send>,
    readiness: File,
    child_done: Arc<AtomicBool>,
    output: mpsc::SyncSender<Vec<u8>>,
    wake: Wake,
) {
    let mut buffer = [0; 8192];
    loop {
        // The parent retains the slave until this reader drains. Poll an owned
        // duplicate, not a descriptor that the main thread might close/reuse.
        let mut descriptor = libc::pollfd {
            fd: readiness.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        let available = unsafe { libc::poll(&mut descriptor, 1, 25) };
        if available < 0 {
            if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            break;
        }
        if available == 0 {
            if child_done.load(Ordering::SeqCst) {
                break;
            }
            continue;
        }
        match reader.read(&mut buffer) {
            Ok(0) => break,
            Ok(n) => {
                if output.send(buffer[..n].to_vec()).is_err() {
                    break;
                }
                wake.wake();
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => break,
        }
    }
}
