//! AC1: what the agents' facts (`crate::agents::facts`) read from a
//! project's code graph, through a read-only connection that waits 1 s for
//! the indexer. Each function answers one question in a few indexed
//! statements: the hooks that call them have 30 ms at p95.

use super::store::Store;
use anyhow::Result;
use rusqlite::{params, OptionalExtension};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::path::Path;
use std::time::Duration;

/// The project's code graph, read-only, waiting at most `wait` for the
/// indexer; `None` before its first base.
pub fn open(project_dir: &Path, wait: Duration) -> Result<Option<Store>> {
    let Some(store) = super::query::open(project_dir)? else {
        return Ok(None);
    };
    store.conn.busy_timeout(wait)?;
    Ok(Some(store))
}

/// The base's state (`building`, `complete`, `partial`, `stale`); `None`
/// before a base was ever written.
pub fn base_status(store: &Store) -> Result<Option<String>> {
    Ok(store
        .conn
        .query_row("SELECT status FROM meta WHERE id = 1", [], |r| r.get(0))
        .optional()?)
}

/// A task's overlay: its changed files by status, how many are stale, when it
/// was last listed, and whether it is live.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Overlay {
    pub added: usize,
    pub modified: usize,
    pub deleted: usize,
    pub stale: usize,
    pub listed_at: Option<i64>,
    pub live: bool,
}

/// Each task's overlay that the code graph has.
pub fn overlays(store: &Store, sessions: &[String]) -> Result<BTreeMap<String, Overlay>> {
    let mut found = BTreeMap::new();
    let mut session_row = store
        .conn
        .prepare_cached("SELECT live, listed_at FROM overlay_sessions WHERE session = ?1")?;
    let mut counts = store.conn.prepare_cached(
        "SELECT status, count(*), sum(stale) FROM overlays WHERE session = ?1 GROUP BY status",
    )?;
    for session in sessions {
        let Some((live, listed_at)) = session_row
            .query_row([session], |r| Ok((r.get::<_, bool>(0)?, r.get(1)?)))
            .optional()?
        else {
            continue;
        };
        let mut overlay = Overlay {
            live,
            listed_at,
            ..Default::default()
        };
        for row in counts.query_map([session], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, i64>(1)?,
                r.get::<_, Option<i64>>(2)?,
            ))
        })? {
            let (status, count, stale) = row?;
            let count = count.max(0) as usize;
            match status.as_str() {
                "added" => overlay.added = count,
                "modified" => overlay.modified = count,
                _ => overlay.deleted = count,
            }
            overlay.stale += stale.unwrap_or(0).max(0) as usize;
        }
        found.insert(session.clone(), overlay);
    }
    Ok(found)
}

/// MP4: whether a task's overlay holds everything it changed, as far as its last listing
/// knows (false: that one failed or was cut off); `None` when it was never listed.
pub fn whole(store: &Store, session: &str) -> Result<Option<bool>> {
    Ok(store
        .conn
        .prepare_cached(
            "SELECT CASE WHEN tracking_limited THEN 0 WHEN listed_at IS NOT NULL THEN 1 END
             FROM overlay_sessions WHERE session = ?1",
        )?
        .query_row([session], |r| r.get(0))
        .optional()?
        .flatten())
}

/// A task that changed a path: its overlay row's status and when it was seen.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Change {
    pub session: String,
    pub status: String,
    pub observed_at: i64,
    pub stale: bool,
}

/// The tasks (of `sessions`) whose overlays hold `path` (`overlays_path`).
pub fn changes(store: &Store, path: &[u8], sessions: &BTreeSet<String>) -> Result<Vec<Change>> {
    let mut statement = store.conn.prepare_cached(
        "SELECT session, status, observed_at, stale FROM overlays WHERE path = ?1 ORDER BY session",
    )?;
    let rows = statement.query_map([path], |r| {
        Ok(Change {
            session: r.get(0)?,
            status: r.get(1)?,
            observed_at: r.get(2)?,
            stale: r.get(3)?,
        })
    })?;
    let mut found = Vec::new();
    for row in rows {
        let change = row?;
        if sessions.contains(&change.session) {
            found.push(change);
        }
    }
    Ok(found)
}

/// A file one import away from another, that another task changed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Near {
    pub path: Vec<u8>,
    /// The task that changed `path`, and how (`deleted` included: CO2 counts
    /// a changed file "deleted or not").
    pub by: String,
    pub status: String,
    /// `imports`: the asked file imports `path`; `imported_by`: `path`
    /// imports the asked file.
    pub direction: &'static str,
    /// The chain, both ends included (one import: two paths).
    pub via: Vec<Vec<u8>>,
}

/// CO2's dependencies, one import deep, around one file in `session`'s view:
/// the files it imports that `others` changed or deleted (not what this task
/// changed itself: a shared path), and the files `others` changed whose own
/// edges import it. At most `limit`, in path order within each direction.
pub fn near(
    store: &Store,
    session: &str,
    path: &[u8],
    others: &BTreeSet<String>,
    limit: usize,
) -> Result<Vec<Near>> {
    let mut found = Vec::new();
    let own: Option<String> = store
        .conn
        .prepare_cached("SELECT status FROM overlays WHERE session = ?1 AND path = ?2")?
        .query_row(params![session, path], |r| r.get(0))
        .optional()?;
    // Its imports in this task's view: its own edges when it changed the file.
    let targets: Vec<Vec<u8>> = match own.as_deref() {
        Some("deleted") => Vec::new(),
        Some(_) => store
            .conn
            .prepare_cached(
                "SELECT DISTINCT target FROM overlay_edges
                 WHERE session = ?1 AND source = ?2 AND kind = 'imports' AND target IS NOT NULL
                 ORDER BY target",
            )?
            .query_map(params![session, path], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?,
        None => store
            .conn
            .prepare_cached(
                "SELECT DISTINCT e.target FROM file_edges e JOIN files f ON f.id = e.source
                 WHERE f.path = ?1 AND e.kind = 'imports' AND e.target IS NOT NULL
                 ORDER BY e.target",
            )?
            .query_map([path], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?,
    };
    let mut changed_by_me = store
        .conn
        .prepare_cached("SELECT 1 FROM overlays WHERE session = ?1 AND path = ?2")?;
    'targets: for target in targets {
        // MG5: a file isn't near itself.
        if target == path {
            continue;
        }
        if changed_by_me
            .query_row(params![session, &target], |_| Ok(()))
            .optional()?
            .is_some()
        {
            continue;
        }
        for change in changes(store, &target, others)? {
            if change.session == session {
                continue;
            }
            found.push(Near {
                path: target.clone(),
                by: change.session,
                status: change.status,
                direction: "imports",
                via: vec![path.to_vec(), target.clone()],
            });
            if found.len() >= limit {
                break 'targets;
            }
        }
    }
    if found.len() < limit {
        let mut importers = store.conn.prepare_cached(
            "SELECT DISTINCT e.session, e.source, o.status FROM overlay_edges e
             JOIN overlays o ON o.session = e.session AND o.path = e.source
             WHERE e.target = ?1 AND e.kind = 'imports' ORDER BY e.source, e.session",
        )?;
        for row in importers.query_map([path], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, Vec<u8>>(1)?,
                r.get::<_, String>(2)?,
            ))
        })? {
            let (by, source, status) = row?;
            if by == session || !others.contains(&by) || source == path {
                continue;
            }
            found.push(Near {
                path: source.clone(),
                by,
                status,
                direction: "imported_by",
                via: vec![source, path.to_vec()],
            });
            if found.len() >= limit {
                break;
            }
        }
    }
    Ok(found)
}

/// A file whose path contains the query (the base's, and files tasks added),
/// with its owner when the base has one.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FoundFile {
    pub path: Vec<u8>,
    pub owner: Option<String>,
}

/// Files whose path contains `query`, ignoring ASCII case: shorter paths
/// first, at most `limit`.
pub fn find_files(store: &Store, query: &str, limit: usize) -> Result<Vec<FoundFile>> {
    let mut found: Vec<FoundFile> = store
        .conn
        .prepare_cached(
            "SELECT path, owner FROM files WHERE instr(lower(CAST(path AS TEXT)), lower(?1)) > 0
             ORDER BY length(path), path LIMIT ?2",
        )?
        .query_map(params![query, limit as i64], |r| {
            Ok(FoundFile {
                path: r.get(0)?,
                owner: r.get(1)?,
            })
        })?
        .collect::<rusqlite::Result<_>>()?;
    if found.len() < limit {
        let added: Vec<Vec<u8>> = store
            .conn
            .prepare_cached(
                "SELECT DISTINCT path FROM overlays
                 WHERE status = 'added' AND instr(lower(CAST(path AS TEXT)), lower(?1)) > 0
                 ORDER BY length(path), path LIMIT ?2",
            )?
            .query_map(params![query, limit as i64], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        let known: BTreeSet<Vec<u8>> = found.iter().map(|f| f.path.clone()).collect();
        for path in added {
            if found.len() >= limit {
                break;
            }
            if !known.contains(&path) {
                found.push(FoundFile { path, owner: None });
            }
        }
    }
    Ok(found)
}

/// For each of `owners`, the tasks (of `sessions`) that changed a base file it
/// owns, with how many.
pub fn owners_changed(
    store: &Store,
    owners: &[String],
    sessions: &BTreeSet<String>,
) -> Result<HashMap<String, BTreeMap<String, usize>>> {
    let mut found: HashMap<String, BTreeMap<String, usize>> = HashMap::new();
    let mut statement = store.conn.prepare_cached(
        "SELECT o.session, count(*) FROM files f JOIN overlays o ON o.path = f.path
         WHERE f.owner = ?1 GROUP BY o.session",
    )?;
    for owner in owners {
        for row in statement.query_map([owner], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?))
        })? {
            let (session, count) = row?;
            if sessions.contains(&session) {
                found
                    .entry(owner.clone())
                    .or_default()
                    .insert(session, count.max(0) as usize);
            }
        }
    }
    Ok(found)
}

/// Every owner the base's files have (a system search matches their names).
pub fn owners(store: &Store) -> Result<Vec<String>> {
    Ok(store
        .conn
        .prepare_cached("SELECT DISTINCT owner FROM files WHERE owner IS NOT NULL")?
        .query_map([], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?)
}

/// ND4's grouping of a task's changed files by the system owning them
/// (`query::footprint`'s rule and order): a file the base holds takes its
/// owner, grouped in one query; a file it doesn't (an added one) takes the
/// system owning most of the base's files in its nearest folder that has any,
/// walked per folder with `folders` (a cache the caller keeps across tasks).
/// The most changed first, then by owner (unowned last among equals); at
/// most `limit`.
pub fn systems(
    store: &Store,
    session: &str,
    limit: usize,
    folders: &mut HashMap<Vec<u8>, Option<String>>,
) -> Result<Vec<(Option<String>, usize)>> {
    let mut counts: BTreeMap<Option<String>, usize> = BTreeMap::new();
    for row in store
        .conn
        .prepare_cached(
            "SELECT f.owner, count(*) FROM overlays o JOIN files f ON f.path = o.path
             WHERE o.session = ?1 AND o.status != 'added' GROUP BY f.owner",
        )?
        .query_map([session], |r| {
            Ok((
                r.get::<_, Option<String>>(0)?,
                r.get::<_, i64>(1)?.max(0) as usize,
            ))
        })?
    {
        let (owner, count) = row?;
        *counts.entry(owner).or_default() += count;
    }
    let outside: Vec<Vec<u8>> = store
        .conn
        .prepare_cached(
            // An added file is one the base doesn't hold (LM5a), and a
            // modified or deleted one is the base's.
            "SELECT path FROM overlays WHERE session = ?1 AND status = 'added'",
        )?
        .query_map([session], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    for path in outside {
        let mut folder = path;
        let mut visited = Vec::new();
        let found = loop {
            let cut = folder.iter().rposition(|b| *b == b'/');
            folder.truncate(cut.unwrap_or(0));
            if let Some(found) = folders.get(&folder) {
                break found.clone();
            }
            visited.push(folder.clone());
            let found = store.folder_owner(&folder)?;
            if found.is_some() || folder.is_empty() {
                break found;
            }
        };
        for folder in visited {
            folders.insert(folder, found.clone());
        }
        *counts.entry(found).or_default() += 1;
    }
    let mut systems: Vec<(Option<String>, usize)> = counts.into_iter().collect();
    systems.sort_by(|(a, x), (b, y)| y.cmp(x).then((a.is_none(), a).cmp(&(b.is_none(), b))));
    systems.truncate(limit);
    Ok(systems)
}

/// A pair seen from one task: shared paths, the first of them, delete/modify.
pub type SharedPair = (usize, Vec<Vec<u8>>, usize);

/// What one task shares with each other task (of `others`): CO1's pairs seen
/// from its side, `(count, the first paths in path order, delete/modify
/// count)`, read through its own rows and `overlays_path`.
pub fn shared_with(
    store: &Store,
    session: &str,
    others: &BTreeSet<String>,
    top: usize,
) -> Result<BTreeMap<String, SharedPair>> {
    let mut found: BTreeMap<String, SharedPair> = BTreeMap::new();
    let mut statement = store.conn.prepare_cached(
        "SELECT b.session, a.path, a.status = 'deleted', b.status = 'deleted'
         FROM overlays a JOIN overlays b ON b.path = a.path AND b.session != a.session
         WHERE a.session = ?1 ORDER BY b.session, a.path",
    )?;
    for row in statement.query_map([session], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, Vec<u8>>(1)?,
            r.get::<_, bool>(2)?,
            r.get::<_, bool>(3)?,
        ))
    })? {
        let (other, path, mine_deleted, theirs_deleted) = row?;
        if !others.contains(&other) {
            continue;
        }
        let entry = found.entry(other).or_default();
        entry.0 += 1;
        if entry.1.len() < top {
            entry.1.push(path);
        }
        entry.2 += usize::from(mine_deleted != theirs_deleted);
    }
    Ok(found)
}
