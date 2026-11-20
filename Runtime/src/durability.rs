//! TP1: transactions that needn't reach the disk before they return.
//!
//! The loop's connection is `synchronous=FULL`: each commit fsyncs the WAL.
//! A `Relaxed` guard makes the transactions taken under it `NORMAL` (no fsync
//! at commit; SQLite's WAL stays consistent, and a process that is killed
//! keeps every commit). The next FULL commit on any connection makes them
//! durable too, as the WAL is synced in order, so lifecycle records keep
//! their guarantee and carry the relaxed writes before them with them.
use rusqlite::Connection;
use std::cell::Cell;

thread_local! {
    static RELAXED: Cell<bool> = const { Cell::new(false) };
}

/// Whether the commit now running on this thread is a relaxed one (for
/// `crate::health`'s timing and its slow-disk test hook).
pub fn relaxed_now() -> bool {
    RELAXED.with(Cell::get)
}

/// `synchronous=NORMAL` until dropped, then `FULL` again.
pub struct Relaxed<'a>(&'a Connection);

impl<'a> Relaxed<'a> {
    pub fn new(connection: &'a Connection) -> rusqlite::Result<Self> {
        connection.pragma_update(None, "synchronous", "NORMAL")?;
        RELAXED.with(|relaxed| relaxed.set(true));
        Ok(Self(connection))
    }
}

impl Drop for Relaxed<'_> {
    fn drop(&mut self) {
        RELAXED.with(|relaxed| relaxed.set(false));
        if let Err(error) = self.0.pragma_update(None, "synchronous", "FULL") {
            // Never left relaxed: a connection that can't be made FULL again
            // must not take another write.
            panic!("restoring synchronous=FULL failed: {error}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_relaxed_guard_restores_full_durability() {
        let connection = Connection::open_in_memory().unwrap();
        connection
            .pragma_update(None, "synchronous", "FULL")
            .unwrap();
        let level = || -> i64 {
            connection
                .pragma_query_value(None, "synchronous", |r| r.get(0))
                .unwrap()
        };
        {
            let _relaxed = Relaxed::new(&connection).unwrap();
            assert_eq!(level(), 1);
            assert!(relaxed_now());
        }
        assert_eq!(level(), 2);
        assert!(!relaxed_now());
    }
}
