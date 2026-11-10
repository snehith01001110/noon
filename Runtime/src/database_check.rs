//! SP6: which integrity check the runtime's start runs. After a clean
//! shutdown (`serve` ended normally and left the `clean-shutdown` file in its
//! data folder), SQLite's `quick_check`; after anything else (a crash,
//! `kill -9`, power loss, a first start of this version), the full
//! `integrity_check`. The file is taken away before the database opens, so a
//! runtime that dies before its own clean shutdown leaves the next start the
//! full check. It lives beside the database, never in it: a shutdown writes
//! nothing to the database. Other openers (workers, tests) always run
//! `quick_check`, as before.
use anyhow::{bail, Result};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::{path::Path, time::Instant};

/// The file a clean shutdown leaves in the data folder.
pub const CLEAN_SHUTDOWN: &str = "clean-shutdown";

/// At `serve`'s start: whether the last runtime shut down cleanly. The mark is
/// removed here; one that can't be removed counts as unclean.
pub fn take_clean_mark(data: &Path) -> bool {
    let mark = data.join(CLEAN_SHUTDOWN);
    let present = std::fs::symlink_metadata(&mark).is_ok_and(|m| m.is_file());
    std::fs::remove_file(&mark).is_ok() && present
}

/// Written once `serve` has stopped its tasks and is about to exit normally
/// (a temporary file renamed into place).
pub fn mark_clean(data: &Path) -> Result<()> {
    let temporary = data.join(format!(".{CLEAN_SHUTDOWN}.tmp"));
    std::fs::write(&temporary, crate::protocol::now().to_string())?;
    std::fs::rename(&temporary, data.join(CLEAN_SHUTDOWN))?;
    Ok(())
}

/// Runs the check: the full one when `full`. Returns what ran and how long it
/// took, for `hello`'s `startup_ms`.
pub fn run(conn: &Connection, full: bool) -> Result<Value> {
    let started = Instant::now();
    let pragma = if full {
        "PRAGMA integrity_check"
    } else {
        "PRAGMA quick_check"
    };
    let check: String = conn.query_row(pragma, [], |r| r.get(0))?;
    if check != "ok" {
        bail!("database integrity check failed: {check}; data preserved");
    }
    let check_ms = started.elapsed().as_secs_f64() * 1000.0;
    Ok(json!({"check": if full { "full" } else { "quick" }, "check_ms": round(check_ms)}))
}

/// Milliseconds to a tenth.
pub fn round(ms: f64) -> f64 {
    (ms * 10.0).round() / 10.0
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::database::Database;

    /// As `serve` starts: the mark taken, then the database opened.
    fn start(data: &Path) -> String {
        let clean = take_clean_mark(data);
        let (_, timings) = Database::open_with(&data.join("atlas.sqlite3"), !clean).unwrap();
        timings["check"].as_str().unwrap().to_owned()
    }

    #[test]
    fn only_a_clean_shutdown_earns_the_quick_check() {
        let dir = tempfile::tempdir().unwrap();
        let data = dir.path();
        assert_eq!(start(data), "full", "a new data folder");
        assert_eq!(
            start(data),
            "full",
            "the last start never shut down cleanly"
        );
        mark_clean(data).unwrap();
        assert_eq!(start(data), "quick", "after a clean shutdown");
        assert!(!data.join(CLEAN_SHUTDOWN).exists(), "taken at start");
        assert_eq!(start(data), "full", "the mark is used once");
        // Workers and tests keep the quick check and never touch the mark.
        mark_clean(data).unwrap();
        drop(Database::open(&data.join("atlas.sqlite3")).unwrap());
        assert!(data.join(CLEAN_SHUTDOWN).exists());
        assert_eq!(start(data), "quick");
    }
}
