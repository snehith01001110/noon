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

/// TP4 repair: input the PTY's writer has no room for yet (an agent reading
/// its input slowly), kept in order and handed over as room appears, rather
/// than dropped once 16 chunks wait. Past `PENDING_LIMIT` it is dropped, as
/// before, with an error; Stop and resize never wait behind it.
#[derive(Default)]
pub(super) struct PendingInput {
    chunks: std::collections::VecDeque<Vec<u8>>,
    bytes: usize,
}

const PENDING_LIMIT: usize = 1 << 20;

impl PendingInput {
    /// Queues a chunk behind those waiting; false (and not kept) past the limit.
    pub(super) fn push(&mut self, chunk: Vec<u8>) -> bool {
        // Nothing to write: never queued, so empty chunks can't pile up
        // behind an agent that isn't reading.
        if chunk.is_empty() {
            return true;
        }
        if self.bytes + chunk.len() > PENDING_LIMIT {
            return false;
        }
        self.bytes += chunk.len();
        self.chunks.push_back(chunk);
        true
    }

    /// Hands the writer what it has room for, in order.
    pub(super) fn pump(&mut self, writer: &mpsc::SyncSender<Vec<u8>>) {
        while let Some(chunk) = self.chunks.pop_front() {
            let length = chunk.len();
            match writer.try_send(chunk) {
                Ok(()) => self.bytes -= length,
                Err(mpsc::TrySendError::Full(chunk)) => {
                    self.chunks.push_front(chunk);
                    return;
                }
                Err(mpsc::TrySendError::Disconnected(_)) => return self.clear(),
            }
        }
    }

    pub(super) fn clear(&mut self) {
        self.chunks.clear();
        self.bytes = 0;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn input_waits_in_order_for_a_slow_writer_and_is_dropped_only_past_the_limit() {
        let (writer, written) = mpsc::sync_channel::<Vec<u8>>(2);
        let mut pending = PendingInput::default();
        for byte in 0..5u8 {
            assert!(pending.push(vec![byte]));
        }
        pending.pump(&writer);
        assert_eq!(written.try_recv().unwrap(), [0]);
        assert_eq!(written.try_recv().unwrap(), [1]);
        assert!(written.try_recv().is_err(), "the writer had room for two");
        let mut rest = Vec::new();
        for _ in 0..3 {
            pending.pump(&writer);
            rest.extend(std::iter::from_fn(|| written.try_recv().ok()).flatten());
        }
        assert_eq!(rest, [2, 3, 4]);
        assert!(
            pending.push(vec![0; PENDING_LIMIT]),
            "up to the limit is kept"
        );
        assert!(!pending.push(vec![0]), "past the limit");
        let waiting = pending.chunks.len();
        assert!(pending.push(Vec::new()), "an empty chunk is accepted");
        assert_eq!(pending.chunks.len(), waiting, "and never queued");
    }
}
