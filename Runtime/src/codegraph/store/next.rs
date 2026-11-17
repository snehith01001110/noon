//! PL26: an update's next index, built beside the served one and copied into it whole
//! (split from store.rs, N9).
use super::*;

impl Store {
    /// PL26: the next index, built beside the one served while an update reads every
    /// file again (a new extractor); made, or the one an interrupted update left
    /// opened again (its build goes on from its last batch). A next index it doesn't
    /// trust is deleted and made again.
    pub fn open_next(project_dir: &Path) -> Result<Store> {
        let dir = open_folder(project_dir)?;
        lock(&dir)?;
        check_family_named(&dir, NEXT_NAME)?;
        let path = resolved(project_dir)?.join(NEXT_NAME);
        match Self::open_writable(&dir, &path) {
            Ok(store) => Ok(store),
            Err(error) if error.downcast_ref::<Untrusted>().is_some() => {
                remove_named(&dir, NEXT_NAME, true)?;
                Self::open_writable(&dir, &path)
            }
            Err(error) => Err(error),
        }
    }

    /// PL26: the finished next index takes the served one's place in one SQLite
    /// transaction on the served database (the online backup API, copied whole in
    /// one step): a reader in the middle of a read keeps its snapshot of the old
    /// index, the next sees the new one whole, and an interruption leaves the old
    /// one served (no file is renamed, so no write-ahead log of one file is ever
    /// read with the other). The tasks' overlays, kept on the served index during
    /// the update, are carried over first and marked stale, so they stay shown
    /// until each task's relist checks them against the new base (LM5b). Then the
    /// next file is deleted.
    pub fn adopt_next(project_dir: &Path, served: &mut Store, mut next: Store) -> Result<()> {
        copy_overlays(&served.conn, &mut next.conn).context("carry the tasks' overlays over")?;
        next.mark_overlays_stale()?;
        {
            let backup = rusqlite::backup::Backup::new(&next.conn, &mut served.conn)
                .context("swap in the updated code graph")?;
            // Every page in one step: one transaction on the served index. Its
            // only writer is this process; a busy answer is a checkpoint, tried
            // again shortly.
            let mut tries = 0;
            loop {
                match backup.step(-1).context("swap in the updated code graph")? {
                    rusqlite::backup::StepResult::Done => break,
                    _ if tries < 400 => {
                        tries += 1;
                        std::thread::sleep(std::time::Duration::from_millis(25));
                    }
                    other => bail!("the updated code graph couldn't be swapped in: {other:?}"),
                }
            }
        }
        // The copy went through the served index's log; give its space back when no
        // reader holds it (best-effort: a reader keeps it until the next checkpoint).
        let _ = served.conn.execute_batch("PRAGMA wal_checkpoint(PASSIVE);");
        drop(next);
        Self::discard_next(project_dir)
    }

    /// PL26: an update's next index, if one was left (by an interrupted update, or
    /// before a full rebuild that makes it moot), deleted.
    pub fn discard_next(project_dir: &Path) -> Result<()> {
        let dir = open_folder(project_dir)?;
        lock(&dir)?;
        check_family_named(&dir, NEXT_NAME)?;
        remove_named(&dir, NEXT_NAME, true)
    }
}

/// The tables a task's overlay lives in, parents first (their foreign keys).
const OVERLAY_TABLES: [&str; 5] = [
    "overlay_sessions",
    "overlays",
    "overlay_edges",
    "overlay_symbols",
    "overlay_symbol_files",
];

/// Replaces `to`'s overlays with `from`'s, in one transaction. Columns are named
/// (`to`'s, from its schema): an index made at an older schema has the columns a
/// migration added last (PL26 review).
fn copy_overlays(from: &rusqlite::Connection, to: &mut rusqlite::Connection) -> Result<()> {
    let tx = to.transaction()?;
    // Its children go with each session (ON DELETE CASCADE).
    tx.execute("DELETE FROM overlay_sessions", [])?;
    for table in OVERLAY_TABLES {
        let names: Vec<String> = {
            let mut info = tx.prepare(&format!("PRAGMA table_info({table})"))?;
            let rows = info.query_map([], |r| r.get::<_, String>(1))?;
            rows.collect::<rusqlite::Result<_>>()?
        };
        let columns = names
            .iter()
            .map(|name| format!("\"{}\"", name.replace('"', "\"\"")))
            .collect::<Vec<_>>()
            .join(", ");
        let marks = vec!["?"; names.len()].join(", ");
        let mut read = from.prepare(&format!("SELECT {columns} FROM {table}"))?;
        let mut write = tx.prepare(&format!("INSERT INTO {table} ({columns}) VALUES ({marks})"))?;
        let mut rows = read.query([])?;
        while let Some(row) = rows.next()? {
            let values = (0..names.len())
                .map(|i| row.get::<_, rusqlite::types::Value>(i))
                .collect::<rusqlite::Result<Vec<_>>>()?;
            write.execute(rusqlite::params_from_iter(values))?;
        }
    }
    tx.commit()?;
    Ok(())
}

/// The database named `file` and its sidecars must be absent or regular files.
pub(super) fn check_family_named(dir: &File, file: &str) -> Result<()> {
    for suffix in std::iter::once("").chain(SIDECARS) {
        let name = format!("{file}{suffix}");
        if stat_at(dir, &name)?.is_some_and(|stat| !is_regular(&stat)) {
            bail!("the code graph's {name} is not a regular file; it was left alone");
        }
    }
    Ok(())
}

pub(super) fn remove_named(dir: &File, file: &str, whole: bool) -> Result<()> {
    let main = whole.then_some("");
    for suffix in main.into_iter().chain(SIDECARS) {
        let name = c_name(&format!("{file}{suffix}"));
        if unsafe { libc::unlinkat(dir.as_raw_fd(), name.as_ptr(), 0) } != 0 {
            let error = std::io::Error::last_os_error();
            if error.raw_os_error() != Some(libc::ENOENT) {
                return Err(error).context("remove the code graph database");
            }
        }
    }
    Ok(())
}
