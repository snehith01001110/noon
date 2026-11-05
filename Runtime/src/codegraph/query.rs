//! LM6: what the whole map reads from a project's code graph, on the
//! inspection lane through a read-only connection, one snapshot per request.
//!
//! - `files`: the base's files in owner, folder, name order (files without an
//!   owner last), as columns: each page's owners, folders and languages are
//!   lists the rows index; `runs` say which owner each stretch of files has.
//!   A file's position in that order is its index, the identity `edges` uses.
//!   Pages are at most `PAGE_BYTES` of JSON; a cursor names the base's
//!   revision and the next index, and is refused once the base has moved.
//! - `edges`: file-to-file edges between two owners' files (or within one),
//!   highest count first, by index. Unresolved imports aren't here.

use super::store::Store;
use crate::architecture::store::MethodError;
use anyhow::{bail, Result};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::Path;

/// A page's JSON stays under this (the app reads 8 MiB lines).
pub const PAGE_BYTES: usize = 6 * 1024 * 1024;
/// The most edges one request returns.
pub const MAX_EDGES: usize = 2_000;

/// Files in the order whose positions are their indexes.
const ORDERED: &str = "SELECT f.id, f.path, f.owner, d.path, f.language, f.size, f.lines
     FROM files f JOIN folders d ON d.id = f.folder
     ORDER BY f.owner IS NULL, f.owner, d.path, f.path";

fn open(project_dir: &Path) -> Result<Option<Store>> {
    let path = super::store::database_path(project_dir);
    if std::fs::symlink_metadata(&path).is_err() {
        return Ok(None);
    }
    Ok(Some(Store::open_read_only(&path)?))
}

fn name(path: &[u8]) -> String {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    String::from_utf8_lossy(name).into_owned()
}

/// Interns `value` in a page list, returning its index.
fn intern(list: &mut Vec<String>, index: &mut HashMap<String, usize>, value: String) -> usize {
    if let Some(i) = index.get(&value) {
        return *i;
    }
    list.push(value.clone());
    index.insert(value, list.len() - 1);
    list.len() - 1
}

/// A cursor is `revision:index`; anything else is `invalid_cursor` (LM8a review).
fn parse_cursor(cursor: &str) -> Result<(i64, usize)> {
    let parsed = cursor
        .split_once(':')
        .and_then(|(revision, index)| Some((revision.parse().ok()?, index.parse().ok()?)));
    parsed.ok_or_else(|| {
        anyhow::Error::new(MethodError::InvalidCursor)
            .context("a code graph cursor is revision:index")
    })
}

/// One page of the base's files, from `cursor` (or the first).
pub fn files(project_dir: &Path, cursor: Option<&str>) -> Result<Value> {
    files_within(project_dir, cursor, PAGE_BYTES)
}

/// `files` with a page budget of `page_bytes`.
pub(super) fn files_within(
    project_dir: &Path,
    cursor: Option<&str>,
    page_bytes: usize,
) -> Result<Value> {
    let Some(store) = open(project_dir)? else {
        return Ok(json!({"status": "none"}));
    };
    let snapshot = store.conn.unchecked_transaction()?;
    let Some(meta) = store.meta()? else {
        return Ok(json!({"status": "none"}));
    };
    let revision = store.revision()?;
    // This snapshot's own count (meta's is the last finished build's).
    let total: i64 = store
        .conn
        .query_row("SELECT count(*) FROM files", [], |r| r.get(0))?;
    let start = match cursor {
        None => 0,
        Some(cursor) => {
            let (at, index) = parse_cursor(cursor)?;
            if at != revision {
                // `invalid_cursor`: the reader starts again (LM8a review).
                return Err(anyhow::Error::new(MethodError::InvalidCursor).context(format!(
                    "the code graph changed since this cursor (revision {at}, now {revision}); start again"
                )));
            }
            index
        }
    };
    let (mut owners, mut folders, mut languages) = (Vec::new(), Vec::new(), Vec::new());
    let (mut owner_index, mut folder_index, mut language_index) =
        (HashMap::new(), HashMap::new(), HashMap::new());
    let mut runs: Vec<Value> = Vec::new();
    let mut rows: Vec<Value> = Vec::new();
    let mut bytes = 512usize;
    let mut next = None;
    let mut run: Option<(Option<String>, usize, usize)> = None;
    let mut statement = store
        .conn
        .prepare(&format!("{ORDERED} LIMIT -1 OFFSET ?1"))?;
    let mut query = statement.query([start as i64])?;
    let mut index = start;
    while let Some(row) = query.next()? {
        let path: Vec<u8> = row.get(1)?;
        let owner: Option<String> = row.get(2)?;
        let folder: Vec<u8> = row.get(3)?;
        let language: Option<String> = row.get(4)?;
        let size: i64 = row.get(5)?;
        let lines: Option<i64> = row.get(6)?;
        let file_name = name(&path);
        // JSON bytes: control characters and quotes are escaped (LM6 review).
        let cost = crate::files::json_len(&file_name) + 40;
        if bytes + cost > page_bytes && !rows.is_empty() {
            next = Some(format!("{revision}:{index}"));
            break;
        }
        bytes += cost;
        let known = folders.len();
        let folder = intern(
            &mut folders,
            &mut folder_index,
            String::from_utf8_lossy(&folder).into_owned(),
        );
        if folders.len() > known {
            bytes += crate::files::json_len(&folders[folder]) + 4;
        }
        let language = language.map_or(-1, |l| {
            intern(&mut languages, &mut language_index, l) as i64
        });
        match &mut run {
            Some((current, _, count)) if *current == owner => *count += 1,
            _ => {
                if let Some((current, first, count)) = run.take() {
                    let o = current.map_or(-1, |o| intern(&mut owners, &mut owner_index, o) as i64);
                    runs.push(json!([o, first, count]));
                }
                // A run, and its owner's id once.
                bytes += 32 + owner.as_deref().map_or(0, crate::files::json_len);
                run = Some((owner, index, 1));
            }
        }
        rows.push(json!([
            folder,
            file_name,
            language,
            size,
            lines.unwrap_or(-1)
        ]));
        index += 1;
    }
    if let Some((current, first, count)) = run.take() {
        let o = current.map_or(-1, |o| intern(&mut owners, &mut owner_index, o) as i64);
        runs.push(json!([o, first, count]));
    }
    drop(query);
    drop(statement);
    snapshot.finish()?;
    Ok(json!({
        "status": meta.status.as_str(),
        "generation": meta.base.generation,
        "publication_id": meta.base.publication_id,
        "head": meta.base.head,
        "revision": revision,
        "files_total": total,
        "first": start,
        "owners": owners,
        "folders": folders,
        "languages": languages,
        "runs": runs,
        "files": rows,
        "next_cursor": next,
    }))
}

/// One owner's files in folder, name order: their ids and paths (LM6: ranked
/// from the owner's own index scan, once, so a request is linear in its
/// owners' files and edges).
/// One owner's file ids in order, and each path's offset among them.
type Owned = (Vec<i64>, HashMap<Vec<u8>, i64>);

fn owned(conn: &rusqlite::Connection, owner: &str) -> Result<Owned> {
    let mut statement = conn.prepare_cached(
        "SELECT f.id, f.path FROM files f JOIN folders d ON d.id = f.folder
         WHERE f.owner = ?1 ORDER BY d.path, f.path",
    )?;
    let mut ids = Vec::new();
    let mut offsets = HashMap::new();
    let mut rows = statement.query([owner])?;
    while let Some(row) = rows.next()? {
        offsets.insert(row.get::<_, Vec<u8>>(1)?, ids.len() as i64);
        ids.push(row.get::<_, i64>(0)?);
    }
    Ok((ids, offsets))
}

/// Owners one `edges` request may name on each side (LM8d: the frames in view).
pub const MAX_EDGE_OWNERS: usize = 64;

/// The edges from `from`'s files to `to`'s (the same owner for edges within
/// one), at `revision`, highest count first, at most `limit` (≤ `MAX_EDGES`),
/// by file index (as `files` orders them).
pub fn edges(
    project_dir: &Path,
    revision: i64,
    from: &str,
    to: &str,
    limit: usize,
) -> Result<Value> {
    edges_among(
        project_dir,
        revision,
        &[from.to_owned()],
        &[to.to_owned()],
        limit,
    )
}

/// LM8d: the edges from any of `from`'s files to any of `to`'s, as `edges`;
/// each side at most `MAX_EDGE_OWNERS` owners (repeats count once).
pub fn edges_among(
    project_dir: &Path,
    revision: i64,
    from: &[String],
    to: &[String],
    limit: usize,
) -> Result<Value> {
    let (from, to) = (dedup(from), dedup(to));
    if from.is_empty()
        || to.is_empty()
        || from.len() > MAX_EDGE_OWNERS
        || to.len() > MAX_EDGE_OWNERS
    {
        return Err(anyhow::Error::new(MethodError::InvalidValue(format!(
            "from and to each name 1 to {MAX_EDGE_OWNERS} owners"
        ))));
    }
    let Some(store) = open(project_dir)? else {
        bail!("this project has no code graph");
    };
    let snapshot = store.conn.unchecked_transaction()?;
    let now = store.revision()?;
    if now != revision {
        return Err(
            anyhow::Error::new(MethodError::InvalidCursor).context(format!(
                "the code graph changed (revision {revision}, now {now}); read its files again"
            )),
        );
    }
    let limit = limit.clamp(1, MAX_EDGES);
    // Each owner's first index, from one pass over the owners (LM8d: a count per
    // owner would scan the files before it, 64 times on each side).
    let named: Vec<String> = from.iter().chain(to.iter()).cloned().collect();
    let firsts = first_indexes(&store.conn, &named)?;
    // Every target file of `to`'s owners, by path, at its absolute index.
    let mut targets: HashMap<Vec<u8>, i64> = HashMap::new();
    for owner in &to {
        let Some(&first) = firsts.get(owner) else {
            continue;
        };
        let (_, offsets) = owned(&store.conn, owner)?;
        targets.extend(offsets.into_iter().map(|(path, at)| (path, first + at)));
    }
    let mut found: Vec<(i64, i64, i64, String)> = Vec::new();
    {
        let mut statement = store.conn.prepare(
            "SELECT e.source, e.target, e.count, e.confidence
             FROM files f JOIN file_edges e ON e.source = f.id
             WHERE f.owner = ?1 AND e.target IS NOT NULL",
        )?;
        for owner in &from {
            let Some(&first) = firsts.get(owner) else {
                continue;
            };
            let (sources, _) = owned(&store.conn, owner)?;
            let source_offset: HashMap<i64, i64> = sources
                .iter()
                .enumerate()
                .map(|(i, id)| (*id, first + i as i64))
                .collect();
            let mut rows = statement.query([owner])?;
            while let Some(row) = rows.next()? {
                let target: Vec<u8> = row.get(1)?;
                let (Some(s), Some(t)) = (
                    source_offset.get(&row.get::<_, i64>(0)?),
                    targets.get(&target),
                ) else {
                    continue;
                };
                found.push((*s, *t, row.get(2)?, row.get(3)?));
            }
        }
    }
    snapshot.finish()?;
    found.sort_by(|a, b| b.2.cmp(&a.2).then(a.0.cmp(&b.0)).then(a.1.cmp(&b.1)));
    let truncated = found.len() > limit;
    found.truncate(limit);
    let out: Vec<Value> = found
        .into_iter()
        .map(|(s, t, count, confidence)| json!([s, t, count, confidence]))
        .collect();
    Ok(json!({"revision": revision, "edges": out, "truncated": truncated}))
}

/// The first index of each of `owners` that holds files: the files of the
/// owners before it, in one pass over the owners in order (files without an
/// owner come last, as `files` orders them).
fn first_indexes(conn: &rusqlite::Connection, owners: &[String]) -> Result<HashMap<String, i64>> {
    let wanted: std::collections::HashSet<&str> = owners.iter().map(String::as_str).collect();
    let mut statement = conn.prepare_cached(
        "SELECT owner, count(*) FROM files WHERE owner IS NOT NULL GROUP BY owner ORDER BY owner",
    )?;
    let mut rows = statement.query([])?;
    let (mut at, mut out) = (0i64, HashMap::new());
    while let Some(row) = rows.next()? {
        let owner: String = row.get(0)?;
        let count: i64 = row.get(1)?;
        if wanted.contains(owner.as_str()) {
            out.insert(owner, at);
        }
        at += count;
    }
    Ok(out)
}

fn dedup(owners: &[String]) -> Vec<String> {
    let mut out = owners.to_vec();
    out.sort();
    out.dedup();
    out
}

/// LM5a: files one task's part of `live` lists at most, and all tasks together.
pub const MAX_LIVE_FILES: usize = 10_000;
pub const MAX_LIVE_TOTAL: usize = 50_000;
/// LM5a review: the reply's JSON stays under this (the app's line limit is 8 MiB).
pub const MAX_LIVE_BYTES: usize = 6 * 1024 * 1024;

/// LM5a: each of `known`'s overlays (tasks the runtime still has; any other
/// row is a leftover): whether it runs, its revision, and the files it changed
/// against the base, `[path, status]` in path order (`added`, `modified`,
/// `deleted`), at most `MAX_LIVE_FILES` a task and `MAX_LIVE_TOTAL` in all.
pub fn live(project_dir: &Path, known: &std::collections::BTreeSet<String>) -> Result<Value> {
    let Some(store) = open(project_dir)? else {
        return Ok(json!({"status": "none", "sessions": []}));
    };
    let snapshot = store.conn.unchecked_transaction()?;
    let revision = store.revision()?;
    let mut left = MAX_LIVE_TOTAL;
    let mut bytes = 1024usize;
    let mut sessions = Vec::new();
    for session in store
        .sessions()?
        .into_iter()
        .filter(|s| known.contains(&s.row.session))
    {
        let limit = MAX_LIVE_FILES.min(left);
        let mut files = store.overlay_files(&session.row.session, limit + 1)?;
        let mut truncated = files.len() > limit;
        files.truncate(limit);
        // Each entry's JSON: its path (escaped, twice its length at worst for
        // what paths hold) and status.
        bytes += 512;
        let mut kept = 0;
        for (path, _) in &files {
            let size = 24 + String::from_utf8_lossy(path).len() * 2;
            if bytes + size > MAX_LIVE_BYTES {
                truncated = true;
                break;
            }
            bytes += size;
            kept += 1;
        }
        files.truncate(kept);
        left -= files.len();
        sessions.push(json!({
            "session": session.row.session,
            "live": session.row.live,
            "revision": session.revision,
            "overlay_digest": session.overlay_digest,
            "tracking_limited": session.row.tracking_limited,
            // LM5b: rows compared with a base that has changed since.
            "stale": store.stale_rows(&session.row.session)?,
            "listed_at": session.row.listed_at,
            "files": files.into_iter().map(|(path, status)| json!([String::from_utf8_lossy(&path), status.as_str()])).collect::<Vec<_>>(),
            "truncated": truncated,
        }));
    }
    snapshot.finish()?;
    Ok(json!({"status": "complete", "revision": revision, "sessions": sessions}))
}

#[cfg(test)]
mod live_tests {
    use super::*;
    use crate::codegraph::store::{OverlayRow, OverlayStatus, SessionRow};

    #[test]
    fn live_stays_under_its_byte_budget_and_lists_only_known_tasks() {
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        // Two tasks of 10,000 files with paths of 400 bytes: past 6 MiB of JSON.
        for session in ["a", "b"] {
            store
                .put_session(&SessionRow {
                    session: session.into(),
                    worktree: b"/w".to_vec(),
                    head: None,
                    merge_base: None,
                    live: true,
                    listed_at: None,
                    tracking_limited: false,
                })
                .unwrap();
            let mut batch = store.overlay_batch(session).unwrap();
            for n in 0..10_000 {
                let path = format!("{}/{n:05}.js", "d".repeat(390)).into_bytes();
                batch
                    .put(
                        &OverlayRow {
                            path,
                            base_digest: None,
                            digest: Some("sha256:x".into()),
                            status: OverlayStatus::Added,
                            size: Some(1),
                            language: None,
                            observed_at: 1,
                            extracted_at: Some(1),
                            stale: false,
                        },
                        &[],
                    )
                    .unwrap();
            }
            batch.commit().unwrap();
        }
        let known: std::collections::BTreeSet<String> = ["a".to_owned(), "b".to_owned()].into();
        let reply = live(&project, &known).unwrap();
        let size = serde_json::to_vec(&reply).unwrap().len();
        assert!(size <= MAX_LIVE_BYTES, "{size} bytes");
        let sessions = reply["sessions"].as_array().unwrap();
        assert!(sessions.iter().any(|s| s["truncated"] == true));
        // Only the tasks the runtime has.
        let only: std::collections::BTreeSet<String> = ["b".to_owned()].into();
        let reply = live(&project, &only).unwrap();
        assert_eq!(reply["sessions"].as_array().unwrap().len(), 1);
        assert_eq!(reply["sessions"][0]["session"], "b");
    }
}
