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
use std::sync::Mutex;
use std::time::{Duration, Instant};

thread_local! {
    static RELAXED: Cell<bool> = const { Cell::new(false) };
}

/// The longest relaxed writes wait for a synced one (the user's decision:
/// a power cut loses about the last five seconds of them).
pub const SYNC_WITHIN: Duration = Duration::from_secs(5);

/// When the oldest relaxed commit not yet followed by a synced write was
/// made (None: everything is synced).
static UNSYNCED_SINCE: Mutex<Option<Instant>> = Mutex::new(None);

fn unsynced() -> std::sync::MutexGuard<'static, Option<Instant>> {
    UNSYNCED_SINCE
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// A commit of the loop's connection: a relaxed one starts the clock, a
/// synced one (or a checkpoint, which syncs the WAL first) stops it. Called
/// from `crate::health`'s WAL hook.
pub fn committed(relaxed: bool) {
    let mut since = unsynced();
    if relaxed {
        since.get_or_insert_with(Instant::now);
    } else {
        *since = None;
    }
}

/// A synced write when relaxed ones have waited `SYNC_WITHIN`: one FULL
/// transaction with a real change, whose WAL sync carries every relaxed
/// commit before it.
pub fn sync_if_due(connection: &Connection) -> rusqlite::Result<()> {
    if !unsynced().is_some_and(|since| since.elapsed() >= SYNC_WITHIN) {
        return Ok(());
    }
    connection.execute(
        "INSERT INTO metadata(key,value) VALUES('relaxed_synced_at',?1)
         ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        [crate::protocol::now().to_string()],
    )?;
    Ok(())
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
    fn relaxed_writes_get_a_synced_one_within_five_seconds() {
        let dir = tempfile::tempdir().unwrap();
        let mut connection = Connection::open(dir.path().join("t.sqlite3")).unwrap();
        connection
            .pragma_update(None, "journal_mode", "WAL")
            .unwrap();
        connection
            .execute_batch("CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
            .unwrap();
        crate::health::install(&mut connection).unwrap();
        let stamps = || -> i64 {
            connection
                .query_row(
                    "SELECT count(*) FROM metadata WHERE key='relaxed_synced_at'",
                    [],
                    |r| r.get(0),
                )
                .unwrap()
        };
        // The clock is process-wide (other tests commit meanwhile): only this
        // connection's own writes are checked.
        *unsynced() = Some(Instant::now());
        sync_if_due(&connection).unwrap();
        assert_eq!(stamps(), 0, "not yet due");
        for _ in 0..3 {
            *unsynced() = Some(Instant::now() - SYNC_WITHIN);
            sync_if_due(&connection).unwrap();
            if stamps() == 1 {
                break;
            }
        }
        assert_eq!(stamps(), 1, "a synced write once due");
    }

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
