//! TP3: a task's records of its work (file edits the watcher saw, Git
//! observations, its agent's hook reports) are written together, a few
//! times a second, rather than each in its own transaction on the loop.
//!
//! What the loop does with a record at once is unchanged (the map's live
//! overlay, busy, the coordination notes read memory); only the journal row
//! waits, at most `JOURNAL_EVERY`, and is written before anything reads the
//! journal through this connection (`activity.read`, the snapshot, every
//! request that changes or removes tasks), before a task's exit or failure
//! is recorded, and at shutdown. The rows commit without an fsync
//! (`crate::durability`); a synced write follows within five seconds.
use super::Server;
use crate::activity::Observation;
use anyhow::Result;
use std::time::{Duration, Instant};

/// How long a record may wait for its batch.
const JOURNAL_EVERY: Duration = Duration::from_millis(200);
/// A batch is written at once at this many records.
const JOURNAL_BATCH: usize = 64;
/// A batch that fails this many times in a row is dropped (logged), so one
/// record the journal refuses never stops the rest for good.
const JOURNAL_TRIES: u32 = 3;

#[derive(Default)]
pub(super) struct Journal {
    records: Vec<Observation>,
    since: Option<Instant>,
    failures: u32,
}

impl Server {
    /// A record for the journal, written with the next batch.
    pub(super) fn journal(&mut self, record: Observation) {
        self.journal.since.get_or_insert_with(Instant::now);
        self.journal.records.push(record);
    }

    pub(super) fn journal_due(&self) -> bool {
        self.journal.records.len() >= JOURNAL_BATCH
            || self
                .journal
                .since
                .is_some_and(|since| since.elapsed() >= JOURNAL_EVERY)
    }

    /// Writes the waiting records, logging rather than failing: where the
    /// caller goes on regardless (a read, a request, a state save, shutdown).
    /// TP3's review: a state or error record must follow the hook records that
    /// came before it, so a save that can append one writes the batch first.
    pub(super) fn write_journal(&mut self) {
        if let Err(error) = self.flush_journal() {
            diag!("writing activity records failed (kept, tried again): {error:#}");
        }
    }

    /// Writes the waiting records in one relaxed transaction, each in a
    /// savepoint so a record the journal refuses is skipped alone (logged).
    /// On failure of the transaction they wait for the next try (a writer
    /// holding the lock), and after `JOURNAL_TRIES` they are dropped with a
    /// line in the log.
    pub(super) fn flush_journal(&mut self) -> Result<()> {
        if self.journal.records.is_empty() {
            return Ok(());
        }
        let written = (|| -> Result<()> {
            let _relaxed = self.relaxed()?;
            let mut tx = self.db.0.unchecked_transaction()?;
            for record in &self.journal.records {
                let savepoint = tx.savepoint()?;
                match crate::activity::append(&savepoint, record) {
                    Ok(()) => savepoint.commit()?,
                    Err(error) => diag!(
                        "skipped an activity record ({}/{}): {error:#}",
                        record.source,
                        record.kind
                    ),
                }
            }
            Ok(tx.commit()?)
        })();
        match written {
            Ok(()) => {
                self.journal = Journal::default();
                Ok(())
            }
            Err(error) => {
                self.journal.failures += 1;
                if self.journal.failures >= JOURNAL_TRIES {
                    let count = self.journal.records.len();
                    self.journal = Journal::default();
                    diag!("dropped {count} activity records after {JOURNAL_TRIES} failed writes: {error:#}");
                    return Ok(());
                }
                Err(error)
            }
        }
    }
}
