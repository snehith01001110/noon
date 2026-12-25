//! LM2: building a project's base. The repository is listed as the map lists
//! it (`inventory::listing`, the same files a map holds past the file limit),
//! and each file is stored with its digest, `BATCH` files per transaction, so
//! an interrupted build keeps what it committed and another order waits at
//! most one batch. Files the listing no longer names are removed at the end.
//! Each file's owner is the map's: the entity of the build's full publication
//! that owns its path (`structure::Ownership` over all its entities and
//! relations), re-derived from every new map. A file that is read gets its
//! language (`structure::code_language`) and line count (LM3a). Its imports
//! come with LM3b and LM3c.
//!
//! A file whose `lstat` stamp (device, inode, mode, size, modification and
//! change times) equals the one stored when it was read is kept without being
//! read again, so a new map costs a listing and a `stat` per file plus the
//! files that changed. A file changed within `RACY` of the build's start
//! isn't trusted by its stamp (it could change again within the same tick).

use super::store::{BaseMeta, Edge, FileRow, FileStatus, Note, Status, Store};
use crate::architecture::model::{Entity, Publication};
use crate::architecture::structure::{code_language, Ownership};
use crate::architecture::{files, inventory};
use anyhow::{bail, Context, Result};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use std::fs::File;
use std::io::Read;
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::io::{AsRawFd, FromRawFd};
use std::path::{Path, PathBuf};

/// What the base holds and how; a new value reads every base's files once.
/// v2: owners, languages and lines (LM3a). v3: JavaScript, TypeScript and
/// Python imports (LM3b).
pub const EXTRACTOR: &str = "noon.codegraph.base.v4";
/// Files per transaction.
pub const BATCH: usize = 256;
/// Larger regular files are digested by size, as the map's capture does.
const MAX_HASHED: u64 = 16 * 1024 * 1024;

/// Files changed this close to a build's start keep no stamp.
const RACY: std::time::Duration = std::time::Duration::from_secs(2);

/// A regular file's stamp, or None when it changed too recently to trust.
fn stamp(stat: &libc::stat, started: std::time::SystemTime) -> Option<String> {
    let since = started
        .checked_sub(RACY)
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())?;
    let latest = stat.st_mtime.max(stat.st_ctime);
    if latest >= since.as_secs() as i64 {
        return None;
    }
    Some(format!(
        "{}:{}:{}:{}:{}.{}:{}.{}",
        stat.st_dev,
        stat.st_ino,
        stat.st_mode,
        stat.st_size,
        stat.st_mtime,
        stat.st_mtime_nsec,
        stat.st_ctime,
        stat.st_ctime_nsec
    ))
}

/// The stamp a listed path has now without reading it (`lstat` through
/// no-follow parents), when it is a regular file.
fn current_stamp(
    parents: &mut inventory::Parents<'_>,
    path: &[u8],
    started: std::time::SystemTime,
) -> Option<String> {
    let (dir, name) = parents.of(path).ok()?;
    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
    let found = unsafe {
        libc::fstatat(
            dir.as_raw_fd(),
            name.as_ptr(),
            &mut stat,
            libc::AT_SYMLINK_NOFOLLOW,
        )
    };
    (found == 0 && stat.st_mode & libc::S_IFMT == libc::S_IFREG)
        .then(|| stamp(&stat, started))
        .flatten()
}

/// A base to build: the project's newest full map and its repository.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Request {
    pub project: String,
    pub generation: u64,
    pub publication_id: String,
    pub root: PathBuf,
    pub common: PathBuf,
}

/// What the build does after a batch.
pub enum Step {
    Continue,
    /// Stop now: the batches committed so far are kept.
    Stop,
}

/// A finished build.
#[derive(Debug, PartialEq, Eq)]
pub struct Done {
    pub files: i64,
    pub edges: i64,
    /// Files this build read (the others' stamps were unchanged).
    pub read: usize,
    pub status: Status,
    /// Why the database was made again first, if it was.
    pub rebuilt: Option<String>,
}

/// PL26: whether the served index was made by another extractor and is complete
/// (so it stays served while this one's is built beside it).
pub fn is_update(meta: Option<&super::store::Meta>) -> bool {
    meta.is_some_and(|m| {
        m.base.extractor != EXTRACTOR && matches!(m.status, Status::Complete | Status::Partial)
    })
}

/// PL26: whether a build of `project` now is an update (for its progress events).
pub fn updating(data: &Path, project: &str) -> bool {
    project_dir(data, project)
        .ok()
        .and_then(|dir| super::query::open(&dir).ok().flatten())
        .and_then(|store| store.meta().ok().flatten())
        .is_some_and(|meta| is_update(Some(&meta)))
}

/// The project's folder in the runtime's data directory.
pub fn project_dir(data: &Path, project: &str) -> Result<PathBuf> {
    if !crate::architecture::text::is_uuid(project) {
        bail!("not a project id: {project:?}");
    }
    Ok(crate::architecture::jobs::project_directory(data, project))
}

/// One listed path as a base row; None when it vanished or can't be reached
/// without following a link (a replaced parent).
pub(super) fn file_row(
    parents: &mut inventory::Parents<'_>,
    path: &[u8],
    owner: Option<String>,
    started: std::time::SystemTime,
) -> Result<Option<FileRow>> {
    let skipped = |digest: &str| FileRow {
        path: path.to_vec(),
        owner: owner.clone(),
        language: None,
        size: 0,
        lines: None,
        digest: digest.into(),
        flags: 0,
        status: FileStatus::Skipped,
        stamp: None,
    };
    let (dir, name) = match parents.of(path) {
        Ok(found) => found,
        Err(error)
            if matches!(
                error.raw_os_error(),
                Some(libc::ENOENT | libc::ENOTDIR | libc::ELOOP)
            ) =>
        {
            return Ok(None)
        }
        Err(error) => return Err(error).context("read a listed file"),
    };
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            name.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        let error = std::io::Error::last_os_error();
        return match error.raw_os_error() {
            Some(libc::ENOENT) => Ok(None),
            // A symbolic link: listed, never followed.
            Some(libc::ELOOP) => Ok(Some(skipped("link"))),
            _ => Err(error).context("read a listed file"),
        };
    }
    let mut file = unsafe { File::from_raw_fd(fd) };
    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
    if unsafe { libc::fstat(file.as_raw_fd(), &mut stat) } != 0 {
        return Err(std::io::Error::last_os_error()).context("read a listed file");
    }
    if stat.st_mode & libc::S_IFMT != libc::S_IFREG {
        return Ok(Some(skipped("other")));
    }
    // The stamp is taken before reading: a write during the read changes it,
    // so the next build reads the file again.
    let stamp = stamp(&stat, started);
    let size = stat.st_size as u64;
    let (digest, lines) = if size > MAX_HASHED {
        (format!("size:{size}"), None)
    } else {
        let mut hasher = Sha256::new();
        let mut buffer = vec![0u8; 64 * 1024];
        let (mut newlines, mut last) = (0i64, None);
        loop {
            let n = file.read(&mut buffer)?;
            if n == 0 {
                break;
            }
            hasher.update(&buffer[..n]);
            newlines += buffer[..n].iter().filter(|b| **b == b'\n').count() as i64;
            last = Some(buffer[n - 1]);
        }
        // A last line without its newline still counts.
        let lines = newlines + i64::from(last.is_some_and(|b| b != b'\n'));
        (format!("sha256:{:x}", hasher.finalize()), Some(lines))
    };
    Ok(Some(FileRow {
        path: path.to_vec(),
        owner,
        language: code_language(path).map(|(language, _)| language.to_owned()),
        size: size as i64,
        lines,
        digest,
        flags: 0,
        status: FileStatus::Extracted,
        stamp,
    }))
}

/// The build's map: its full publication, verified, which must be the one asked
/// for (an older or pruned one fails; a newer map's order follows).
fn publication(dir: &Path, request: &Request) -> Result<Publication> {
    let folder = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(dir.join("publications"))
        .context("the project's maps are unavailable")?;
    let (publication, _) = files::read(&folder, &format!("{}.full.json", request.generation))?;
    if publication.publication_id != request.publication_id {
        bail!("map {} isn't the one asked for", request.generation);
    }
    Ok(publication)
}

fn stored_paths(store: &Store) -> Result<BTreeSet<Vec<u8>>> {
    let mut statement = store.conn.prepare("SELECT path FROM files")?;
    let rows = statement.query_map([], |r| r.get::<_, Vec<u8>>(0))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// Builds the base for `request` in the project's folder under `data`.
/// `progress` hears (files done, files listed) after each batch; `between`
/// decides after each batch whether to go on. None when it stopped.
pub fn build(
    data: &Path,
    request: &Request,
    progress: &mut dyn FnMut(usize, usize, bool),
    between: &mut dyn FnMut(&mut Store) -> Step,
) -> Result<Option<(Done, Store)>> {
    let started = std::time::SystemTime::now();
    let dir = project_dir(data, &request.project)?;
    let opened = Store::open(&dir)?;
    let (mut store, rebuilt) = (opened.store, opened.rebuilt);
    let meta = store.meta()?;
    // PL26: a new extractor reads every file again; the last complete index stays
    // served meanwhile, and the new one is built beside it and swapped in whole.
    // The served index stays open meanwhile: the tasks' deltas go on into it
    // (`between` is handed it), so their overlays move while the update builds.
    let updating = is_update(meta.as_ref());
    let mut served = None;
    if updating {
        let next = Store::open_next(&dir)?;
        served = Some(std::mem::replace(&mut store, next));
    } else {
        // A next index an earlier update left is moot.
        Store::discard_next(&dir)?;
    }
    // Rows another extractor made are read again. An update's own rows are the
    // next index's: an interrupted update, started again for a newer map or
    // listing, doesn't read again the files it already read.
    let next_meta = if updating { store.meta()? } else { None };
    let made_by = if updating {
        next_meta.as_ref()
    } else {
        meta.as_ref()
    };
    let stamps = match made_by {
        Some(meta) if meta.base.extractor == EXTRACTOR => store.stamps()?,
        _ => Default::default(),
    };
    let mut between = |building: &mut Store| match served.as_mut() {
        Some(served) => between(served),
        None => between(building),
    };
    // The same map, already built: nothing to do.
    if let Some(meta) = meta {
        if meta.base.publication_id == request.publication_id
            && meta.base.generation == request.generation as i64
            && meta.base.extractor == EXTRACTOR
            && matches!(meta.status, Status::Complete | Status::Partial)
        {
            return Ok(Some((
                Done {
                    files: meta.files,
                    edges: meta.edges,
                    read: 0,
                    status: meta.status,
                    rebuilt,
                },
                store,
            )));
        }
    }
    // Only the ownership claims and entity ids are kept: the map itself (up to
    // 64 MiB) is let go before the first batch.
    let (ownership, ids) = {
        let map = publication(&dir, request)?;
        let entities: Vec<&Entity> = map.entities.iter().collect();
        let ownership = Ownership::new(&entities, &map.relations);
        let ids: Vec<String> = map.entities.iter().map(|e| e.id.clone()).collect();
        (ownership, ids)
    };
    // The map's freed memory goes back to the system now, not at some later
    // allocation (`malloc_zone_pressure_relief`, every zone).
    crate::allocator::release_memory();
    let owner = |path: &[u8]| ownership.owner_of(path).map(|i| ids[i].clone());
    let git = inventory::reader(
        &request.root,
        &request.common,
        std::time::Instant::now() + std::time::Duration::from_secs(120),
    )?;
    let mut listed = inventory::listing(&git, inventory::EVERYTHING_LIMITS.max_files)?;
    // Byte order (the listing's already), so neighbouring paths share their
    // open folders (`Parents`).
    listed.paths.sort_unstable();
    // LM5b: whether this build changes the base, for the overlays compared with it.
    let started_revision = store.revision()?;
    // An interrupted build of the same map and listing goes on from its last
    // committed batch.
    let resume = store.begin_base(
        &BaseMeta {
            extractor: EXTRACTOR.into(),
            generation: request.generation as i64,
            head: listed.head.clone(),
            index_sha256: listed.index_sha256.clone(),
            publication_id: request.publication_id.clone(),
        },
        &super::ids::listing_digest(&listed.paths),
    )?;
    let resume = usize::try_from(resume).unwrap_or(0).min(listed.paths.len());
    let root = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_CLOEXEC)
        .open(git.root.as_path())
        .context("the repository root is unavailable")?;
    // Folders stay open for neighbouring paths (MD1's walk), instead of being
    // reopened from the root for every file.
    let mut parents = inventory::Parents::new(&root);
    let total = listed.paths.len();
    let mut read = 0usize;
    let mut done = resume;
    // An update says so at once: the last index's tiles stay shown meanwhile.
    if done > 0 || updating {
        progress(done, total, updating);
    }
    for chunk in listed.paths[resume..].chunks(BATCH) {
        if let Step::Stop = between(&mut store) {
            return Ok(None);
        }
        let mut batch = store.base_batch()?;
        for path in chunk {
            let owner = owner(path);
            if let Some((stored, stored_owner)) = stamps.get(path) {
                if current_stamp(&mut parents, path, started).as_ref() == Some(stored) {
                    // Unchanged; a new map may still have moved it.
                    if *stored_owner != owner {
                        batch.set_owner(path, owner.as_deref())?;
                    }
                    continue;
                }
            }
            read += 1;
            match file_row(&mut parents, path, owner, started)? {
                // A file read again with the same content keeps its edges.
                Some(row) => batch.put_row(&row)?,
                // Gone since the listing: not part of the base.
                None => batch.remove_file(path)?,
            }
        }
        done += chunk.len();
        batch.resume_at(done as i64)?;
        batch.commit()?;
        progress(done, total, updating);
    }
    let listed: BTreeSet<&[u8]> = listed.paths.iter().map(Vec::as_slice).collect();
    let stale: Vec<Vec<u8>> = stored_paths(&store)?
        .into_iter()
        .filter(|path| !listed.contains(path.as_slice()))
        .collect();
    for chunk in stale.chunks(BATCH) {
        if let Step::Stop = between(&mut store) {
            return Ok(None);
        }
        let mut batch = store.base_batch()?;
        for path in chunk {
            batch.remove_file(path)?;
        }
        batch.commit()?;
    }
    // LM3b: import edges, written only where they changed.
    let rows = store.file_rows()?;
    let Some(extraction) = super::extract::extract(&mut store, &mut parents, &rows, &mut between)?
    else {
        return Ok(None);
    };
    let mut stored = store.edges_by_source()?;
    let mut changed: Vec<(Vec<u8>, Vec<Edge>)> = Vec::new();
    for (path, edges) in extraction.edges {
        let before = stored.remove(&path).unwrap_or_default();
        if before != edges {
            changed.push((path, edges));
        }
    }
    // Files that had edges and no longer have an analyzer.
    changed.extend(stored.into_keys().map(|path| (path, Vec::new())));
    for chunk in changed.chunks(BATCH) {
        if let Step::Stop = between(&mut store) {
            return Ok(None);
        }
        let mut batch = store.base_batch()?;
        for (path, edges) in chunk {
            batch.set_edges(path, edges)?;
        }
        batch.commit()?;
    }
    let mut batch = store.base_batch()?;
    batch.prune_parsed(&super::extract::cache_keys())?;
    batch.commit()?;
    let mut notes: Vec<Note> = rebuilt
        .iter()
        .map(|why| Note {
            code: "rebuilt".into(),
            message: format!("The code graph was made again: {why}"),
        })
        .collect();
    let partial = !extraction.notes.is_empty();
    notes.extend(extraction.notes);
    let status = if partial {
        Status::Partial
    } else {
        Status::Complete
    };
    let meta = store.finish_base(status, &notes)?;
    // LM5b: a base that changed (or a resumed build, whose first part changed it
    // earlier) leaves every overlay row stale until a delta checks it again: the
    // relist each task gets after a new base (LM4).
    if resume > 0 || store.revision()? != started_revision {
        store.mark_overlays_stale()?;
    }
    if let Some(mut served) = served {
        Store::adopt_next(&dir, &mut served, store)?;
        store = served;
    }
    Ok(Some((
        Done {
            files: meta.files,
            edges: meta.edges,
            read,
            status: meta.status,
            rebuilt,
        },
        store,
    )))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stat_at(seconds_ago: u64, started: std::time::SystemTime) -> libc::stat {
        let mut stat: libc::stat = unsafe { std::mem::zeroed() };
        stat.st_mode = libc::S_IFREG | 0o644;
        stat.st_size = 10;
        let at = started - std::time::Duration::from_secs(seconds_ago);
        let secs = at.duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64;
        stat.st_mtime = secs;
        stat.st_ctime = secs;
        stat
    }

    #[test]
    fn a_file_changed_just_before_a_build_keeps_no_stamp() {
        // A write within the same tick after the stamp wouldn't change it, so a
        // file changed within RACY of the build's start is read next time.
        let started = std::time::SystemTime::now();
        assert!(stamp(&stat_at(0, started), started).is_none());
        assert!(stamp(&stat_at(1, started), started).is_none());
        assert!(stamp(&stat_at(10, started), started).is_some());
        // The change time counts too (a write that kept the modification time).
        let mut kept = stat_at(10, started);
        kept.st_ctime = stat_at(0, started).st_ctime;
        assert!(stamp(&kept, started).is_none());
        // Every stamped fact tells two files apart.
        let a = stat_at(10, started);
        let mut b = a;
        b.st_ino += 1;
        assert_ne!(stamp(&a, started), stamp(&b, started));
    }
}
