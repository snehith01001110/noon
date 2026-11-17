//! PL26: an update's next index, built beside the served one and swapped in whole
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

    /// PL26: the next index takes the served one's place in one step: written whole
    /// into its own file (no write-ahead log left), then renamed over the served
    /// database, whose old sidecars go with it; a reader that had the old one open
    /// keeps reading it until it closes, and its space is returned then. Reopened
    /// as `open` does.
    pub fn promote_next(project_dir: &Path, next: Store) -> Result<Opened> {
        next.conn
            .execute_batch("PRAGMA wal_checkpoint(TRUNCATE); PRAGMA journal_mode=DELETE;")
            .context("finish the updated code graph")?;
        drop(next);
        {
            let dir = open_folder(project_dir)?;
            lock(&dir)?;
            check_family_named(&dir, NEXT_NAME)?;
            check_family(&dir)?;
            let (from, to) = (c_name(NEXT_NAME), c_name(FILE_NAME));
            if unsafe {
                libc::renameat(dir.as_raw_fd(), from.as_ptr(), dir.as_raw_fd(), to.as_ptr())
            } != 0
            {
                return Err(std::io::Error::last_os_error())
                    .context("swap in the updated code graph");
            }
            // The served database's log and index belonged to the one just replaced.
            remove_named(&dir, FILE_NAME, false)?;
            remove_named(&dir, NEXT_NAME, false)?;
        }
        Self::open(project_dir)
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
