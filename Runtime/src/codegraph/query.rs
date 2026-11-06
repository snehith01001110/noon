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

use super::store::{OverlayStatus, Store};
use crate::architecture::store::MethodError;
use anyhow::{bail, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use std::path::Path;

/// A page's JSON stays under this (the app reads 8 MiB lines).
pub const PAGE_BYTES: usize = 6 * 1024 * 1024;
/// The most edges one request returns.
pub const MAX_EDGES: usize = 2_000;

/// Files in the order whose positions are their indexes.
const ORDERED: &str = "SELECT f.id, f.path, f.owner, d.path, f.language, f.size, f.lines
     FROM files f JOIN folders d ON d.id = f.folder
     ORDER BY f.owner IS NULL, f.owner, d.path, f.path";

pub(crate) fn open(project_dir: &Path) -> Result<Option<Store>> {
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

/// MS6: pairs of owners (systems) the base's resolved file edges connect,
/// most connected first, with their file edges by confidence; the totals; the
/// unresolved imports by language. The whole map's bundles and legend. Base
/// only (a task's overlay doesn't change it).
pub const MAX_SUMMARY_PAIRS: usize = 50_000;
pub fn edge_summary(project_dir: &Path, revision: i64) -> Result<Value> {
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
    let mut owners: Vec<String> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::new();
    let mut pairs: BTreeMap<(usize, usize), (i64, i64)> = BTreeMap::new();
    {
        let mut statement = snapshot.prepare(
            "SELECT a.owner, b.owner, e.confidence, count(*)
             FROM file_edges e JOIN files a ON a.id = e.source JOIN files b ON b.path = e.target
             WHERE e.target IS NOT NULL AND a.owner IS NOT NULL AND b.owner IS NOT NULL
               AND a.owner != b.owner
             GROUP BY 1, 2, 3",
        )?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let (a, b, confidence, n): (String, String, String, i64) =
                (row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?);
            let (a, b) = (
                intern(&mut owners, &mut index, a),
                intern(&mut owners, &mut index, b),
            );
            let entry = pairs.entry((a, b)).or_default();
            if confidence == "likely" {
                entry.1 += n;
            } else {
                entry.0 += n;
            }
        }
    }
    let mut totals = (0i64, 0i64);
    {
        let mut statement = snapshot.prepare(
            "SELECT confidence, count(*) FROM file_edges WHERE target IS NOT NULL GROUP BY 1",
        )?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let (confidence, n): (String, i64) = (row.get(0)?, row.get(1)?);
            if confidence == "likely" {
                totals.1 += n;
            } else {
                totals.0 += n;
            }
        }
    }
    let mut unresolved = serde_json::Map::new();
    {
        let mut statement = snapshot.prepare(
            "SELECT coalesce(f.language, ''), count(*)
             FROM file_edges e JOIN files f ON f.id = e.source
             WHERE e.target IS NULL GROUP BY 1",
        )?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let (language, n): (String, i64) = (row.get(0)?, row.get(1)?);
            if !language.is_empty() {
                unresolved.insert(language, json!(n));
            }
        }
    }
    // MS9: the project's most imported files (by the files importing them).
    let mut hubs: Vec<Value> = Vec::new();
    {
        let mut statement = snapshot.prepare(
            "SELECT target, count(DISTINCT source) FROM file_edges WHERE target IS NOT NULL
             GROUP BY target ORDER BY 2 DESC, target LIMIT ?1",
        )?;
        let mut rows = statement.query([MAX_HUBS as i64])?;
        while let Some(row) = rows.next()? {
            let (path, n): (Vec<u8>, i64) = (row.get(0)?, row.get(1)?);
            hubs.push(json!([String::from_utf8_lossy(&path), n]));
        }
    }
    let mut list: Vec<((usize, usize), (i64, i64))> = pairs.into_iter().collect();
    list.sort_by(|x, y| {
        (y.1 .0 + y.1 .1)
            .cmp(&(x.1 .0 + x.1 .1))
            .then(x.0.cmp(&y.0))
    });
    let truncated = list.len() > MAX_SUMMARY_PAIRS;
    list.truncate(MAX_SUMMARY_PAIRS);
    let pairs: Vec<Value> = list
        .into_iter()
        .map(|((a, b), (exact, likely))| json!([a, b, exact, likely]))
        .collect();
    Ok(json!({
        "revision": revision,
        "owners": owners,
        "pairs": pairs,
        "totals": {"exact": totals.0, "likely": totals.1},
        "unresolved": unresolved,
        "truncated": truncated,
        "hubs": hubs,
    }))
}

/// MS9: files a file's rows list at most, each way.
pub const MAX_FILE_EDGES: usize = 500;

/// MS9: a base file's resolved edges, each way: the files it imports and the
/// files importing it, each with its owner and confidence (exact when any of
/// the pair's edges is), by path; at most `MAX_FILE_EDGES` each way
/// (`truncated`), and the counts in full.
pub fn file_edges(project_dir: &Path, revision: i64, path: &str) -> Result<Value> {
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
    let read = |sql: &str| -> Result<(Vec<Value>, usize)> {
        let mut statement = snapshot.prepare(sql)?;
        let mut rows = statement.query([path.as_bytes()])?;
        let mut out: Vec<Value> = Vec::new();
        let mut count = 0usize;
        while let Some(row) = rows.next()? {
            let (other, owner, exact): (Vec<u8>, Option<String>, i64) =
                (row.get(0)?, row.get(1)?, row.get(2)?);
            count += 1;
            if out.len() < MAX_FILE_EDGES {
                let confidence = if exact > 0 { "exact" } else { "likely" };
                out.push(json!([String::from_utf8_lossy(&other), owner, confidence]));
            }
        }
        Ok((out, count))
    };
    let (imports, imports_count) = read(
        "SELECT e.target, t.owner, max(e.confidence = 'exact')
         FROM file_edges e JOIN files s ON s.id = e.source LEFT JOIN files t ON t.path = e.target
         WHERE s.path = ?1 AND e.target IS NOT NULL AND e.target != s.path
         GROUP BY e.target ORDER BY e.target",
    )?;
    let (imported_by, imported_by_count) = read(
        "SELECT s.path, s.owner, max(e.confidence = 'exact')
         FROM file_edges e JOIN files s ON s.id = e.source
         WHERE e.target = ?1 AND s.path != ?1
         GROUP BY s.path ORDER BY s.path",
    )?;
    Ok(json!({
        "revision": revision,
        "path": path,
        "imports": imports,
        "imported_by": imported_by,
        "imports_count": imports_count,
        "imported_by_count": imported_by_count,
        "truncated": imports_count > MAX_FILE_EDGES || imported_by_count > MAX_FILE_EDGES,
    }))
}

/// MS10: owners at most for communities (past it, `limited`).
pub const MAX_COMMUNITY_OWNERS: usize = 10_000;
/// MS10: hub files a community lists at most.
pub const MAX_HUBS: usize = 10;

/// MS10: the whole map's communities: systems whose files import each other
/// more than the rest (Louvain over the owner pairs of `edge_summary`), of two
/// systems or more, the largest (by files) first, each with its most imported
/// files. Base only, on demand.
pub fn communities(project_dir: &Path, revision: i64) -> Result<Value> {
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
    let mut owners: Vec<String> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::new();
    let mut files: Vec<i64> = Vec::new();
    {
        let mut statement = snapshot.prepare(
            "SELECT owner, count(*) FROM files WHERE owner IS NOT NULL GROUP BY 1 ORDER BY 1",
        )?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let (owner, n): (String, i64) = (row.get(0)?, row.get(1)?);
            intern(&mut owners, &mut index, owner);
            files.push(n);
        }
    }
    if owners.len() > MAX_COMMUNITY_OWNERS {
        return Ok(
            json!({"revision": revision, "status": "limited", "reason": "owners", "communities": []}),
        );
    }
    let mut graph = super::communities::Graph {
        edges: vec![BTreeMap::new(); owners.len()],
    };
    {
        let mut statement = snapshot.prepare(
            "SELECT a.owner, b.owner, count(*)
             FROM file_edges e JOIN files a ON a.id = e.source JOIN files b ON b.path = e.target
             WHERE e.target IS NOT NULL AND a.owner IS NOT NULL AND b.owner IS NOT NULL
               AND a.owner != b.owner
             GROUP BY 1, 2",
        )?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let (a, b, n): (String, String, i64) = (row.get(0)?, row.get(1)?, row.get(2)?);
            let (Some(&x), Some(&y)) = (index.get(&a), index.get(&b)) else {
                continue;
            };
            *graph.edges[x].entry(y).or_default() += n as f64;
            *graph.edges[y].entry(x).or_default() += n as f64;
        }
    }
    let membership = super::communities::louvain(&graph);
    // Communities of two owners or more, by files (then first owner).
    let mut groups: BTreeMap<usize, Vec<usize>> = BTreeMap::new();
    for (owner, community) in membership.iter().enumerate() {
        groups.entry(*community).or_default().push(owner);
    }
    let mut kept: Vec<Vec<usize>> = groups.into_values().filter(|g| g.len() >= 2).collect();
    kept.sort_by(|a, b| {
        let (fa, fb) = (
            a.iter().map(|o| files[*o]).sum::<i64>(),
            b.iter().map(|o| files[*o]).sum::<i64>(),
        );
        fb.cmp(&fa).then(a[0].cmp(&b[0]))
    });
    let rank_of: HashMap<usize, usize> = kept
        .iter()
        .enumerate()
        .flat_map(|(rank, g)| g.iter().map(move |o| (*o, rank)))
        .collect();
    // Hubs: each community's most imported files (from other files anywhere).
    let mut hubs: Vec<Vec<(String, i64)>> = vec![Vec::new(); kept.len()];
    {
        let mut statement = snapshot.prepare(
            "SELECT b.path, b.owner, count(*) AS n
             FROM file_edges e JOIN files b ON b.path = e.target
             WHERE e.target IS NOT NULL AND b.owner IS NOT NULL
             GROUP BY b.id ORDER BY n DESC, b.path",
        )?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let (path, owner, n): (Vec<u8>, String, i64) = (row.get(0)?, row.get(1)?, row.get(2)?);
            let Some(rank) = index.get(&owner).and_then(|o| rank_of.get(o)) else {
                continue;
            };
            if hubs[*rank].len() < MAX_HUBS {
                hubs[*rank].push((String::from_utf8_lossy(&path).into_owned(), n));
            }
        }
    }
    let communities: Vec<Value> = kept
        .iter()
        .enumerate()
        .map(|(rank, group)| {
            json!({
                "rank": rank,
                "owners": group.iter().map(|o| owners[*o].clone()).collect::<Vec<_>>(),
                "files": group.iter().map(|o| files[*o]).sum::<i64>(),
                "hubs": hubs[rank].iter().map(|(p, n)| json!([p, n])).collect::<Vec<_>>(),
            })
        })
        .collect();
    Ok(json!({"revision": revision, "status": "complete", "communities": communities}))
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
        // Each entry's JSON: its path, escaped as JSON escapes it (LM5d review:
        // a control character takes six bytes), and status.
        bytes += 512;
        let mut kept = 0;
        for (path, _) in &files {
            let size = 24 + crate::files::json_len(&String::from_utf8_lossy(path));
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

/// LM5d: the most edges one `live_edges` page holds.
pub const MAX_LIVE_EDGES: usize = 50_000;

/// LM5d: one page of a task's overlay edges, the resolved import edges of the
/// files it changed (LM5b), in source then target order, from `cursor` (or the
/// first). Each page interns its paths: an edge is `[source, target, count,
/// confidence]` with indexes into `paths`. A cursor names the session's
/// revision and the next edge, and is refused once that revision has moved.
/// `{"status": "none"}` for a task the runtime doesn't have, or a project
/// without a code graph.
pub fn live_edges(
    project_dir: &Path,
    session: &str,
    known: &std::collections::BTreeSet<String>,
    cursor: Option<&str>,
) -> Result<Value> {
    live_edges_within(project_dir, session, known, cursor, PAGE_BYTES)
}

/// `live_edges` with a page budget of `page_bytes`.
pub(super) fn live_edges_within(
    project_dir: &Path,
    session: &str,
    known: &std::collections::BTreeSet<String>,
    cursor: Option<&str>,
    page_bytes: usize,
) -> Result<Value> {
    let Some(store) = open(project_dir)? else {
        return Ok(json!({"status": "none"}));
    };
    if !known.contains(session) {
        return Ok(json!({"status": "none"}));
    }
    let snapshot = store.conn.unchecked_transaction()?;
    let Some(found) = store.session(session)? else {
        return Ok(json!({"status": "none"}));
    };
    let revision = found.revision;
    let start = match cursor {
        None => 0,
        Some(cursor) => {
            let (at, index) = parse_cursor(cursor)?;
            if at != revision {
                return Err(anyhow::Error::new(MethodError::InvalidCursor).context(format!(
                    "the task's overlay changed since this cursor (revision {at}, now {revision}); start again"
                )));
            }
            index
        }
    };
    // Import edges only, so (source, target) is unique: a total order to page by.
    let offset = i64::try_from(start).map_err(|_| {
        anyhow::Error::new(MethodError::InvalidCursor).context("a code graph cursor out of range")
    })?;
    let mut statement = store.conn.prepare(
        "SELECT source, target, count, confidence FROM overlay_edges
         WHERE session = ?1 AND target IS NOT NULL AND kind = 'imports'
         ORDER BY source, target LIMIT -1 OFFSET ?2",
    )?;
    let mut rows = statement.query(rusqlite::params![session, offset])?;
    let mut paths: Vec<String> = Vec::new();
    let mut index: HashMap<Vec<u8>, usize> = HashMap::new();
    let mut edges: Vec<Value> = Vec::new();
    // The page's JSON: its frame, then each new path as JSON escapes it (LM5d
    // review) and each edge.
    let mut bytes = 1024usize;
    let mut next = None;
    while let Some(row) = rows.next()? {
        let source: Vec<u8> = row.get(0)?;
        let target: Vec<u8> = row.get(1)?;
        let new: usize = [&source, &target]
            .iter()
            .filter(|p| !index.contains_key(p.as_slice()))
            .map(|p| 1 + crate::files::json_len(&String::from_utf8_lossy(p)))
            .sum();
        // A page holds at least one edge, so a cursor always moves on.
        if !edges.is_empty() && (edges.len() == MAX_LIVE_EDGES || bytes + new + 48 > page_bytes) {
            next = Some(format!("{revision}:{}", start + edges.len()));
            break;
        }
        bytes += new + 48;
        let mut intern = |path: Vec<u8>| -> usize {
            *index.entry(path.clone()).or_insert_with(|| {
                paths.push(String::from_utf8_lossy(&path).into_owned());
                paths.len() - 1
            })
        };
        let (s, t) = (intern(source), intern(target));
        let count: i64 = row.get(2)?;
        let confidence: String = row.get(3)?;
        edges.push(json!([s, t, count, confidence]));
    }
    drop(rows);
    drop(statement);
    let stale = store.stale_rows(session)?;
    snapshot.finish()?;
    Ok(
        json!({"status": "complete", "session": session, "revision": revision, "stale": stale,
              "paths": paths, "edges": edges, "next_cursor": next}),
    )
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

    #[test]
    fn live_edges_page_a_task_s_resolved_edges_by_interned_paths() {
        use crate::codegraph::store::{Confidence, Edge, EdgeKind, Target};
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        store
            .put_session(&SessionRow {
                session: "t".into(),
                worktree: b"/w".to_vec(),
                head: None,
                merge_base: None,
                live: true,
                listed_at: None,
                tracking_limited: false,
            })
            .unwrap();
        let edge = |target: Target| Edge {
            target,
            kind: EdgeKind::Imports,
            count: 1,
            confidence: Confidence::Exact,
            resolver: "test".into(),
            reason: None,
            line: Some(1),
        };
        let mut batch = store.overlay_batch("t").unwrap();
        for n in 0..300 {
            let row = OverlayRow {
                path: format!("src/m{n:03}.ts").into_bytes(),
                base_digest: None,
                digest: Some("sha256:x".into()),
                status: OverlayStatus::Added,
                size: Some(1),
                language: None,
                observed_at: 1,
                extracted_at: Some(1),
                stale: false,
            };
            let edges = [
                edge(Target::Path(b"src/shared.ts".to_vec())),
                edge(Target::Unresolved("react".into())),
            ];
            batch.put(&row, &edges).unwrap();
        }
        let (revision, _) = batch.commit().unwrap();
        let known: std::collections::BTreeSet<String> = ["t".to_owned()].into();
        // Pages of about 4 KiB: every resolved edge once, none unresolved.
        let mut cursor: Option<String> = None;
        let mut seen = Vec::new();
        let mut pages = 0;
        loop {
            let page = live_edges_within(&project, "t", &known, cursor.as_deref(), 4096).unwrap();
            assert!(serde_json::to_vec(&page).unwrap().len() <= 4096);
            assert_eq!(page["revision"], revision);
            let paths: Vec<String> = serde_json::from_value(page["paths"].clone()).unwrap();
            for e in page["edges"].as_array().unwrap() {
                let (s, t) = (
                    e[0].as_u64().unwrap() as usize,
                    e[1].as_u64().unwrap() as usize,
                );
                seen.push((paths[s].clone(), paths[t].clone()));
            }
            pages += 1;
            match page["next_cursor"].as_str() {
                Some(next) => cursor = Some(next.to_owned()),
                None => break,
            }
        }
        assert!(pages > 1, "{pages} pages");
        assert_eq!(seen.len(), 300);
        assert!(seen.iter().all(|(_, t)| t == "src/shared.ts"));
        assert_eq!(seen[0].0, "src/m000.ts");
        // The overlay moves: an old cursor is refused.
        let old = live_edges_within(&project, "t", &known, None, 4096).unwrap()["next_cursor"]
            .as_str()
            .unwrap()
            .to_owned();
        let mut batch = store.overlay_batch("t").unwrap();
        batch.remove(b"src/m000.ts").unwrap();
        batch.commit().unwrap();
        let error = live_edges_within(&project, "t", &known, Some(&old), 4096).unwrap_err();
        assert!(matches!(
            error.downcast_ref::<MethodError>(),
            Some(MethodError::InvalidCursor)
        ));
        // LM5d review: paths of control characters, six bytes each in JSON,
        // still keep a page within its budget.
        let mut batch = store.overlay_batch("t").unwrap();
        for n in 0..100 {
            let row = OverlayRow {
                path: format!("src/{}{n:03}.ts", "\u{1}".repeat(200)).into_bytes(),
                base_digest: None,
                digest: Some("sha256:x".into()),
                status: OverlayStatus::Added,
                size: Some(1),
                language: None,
                observed_at: 1,
                extracted_at: Some(1),
                stale: false,
            };
            batch
                .put(
                    &row,
                    &[edge(Target::Path(
                        format!("src/{}t.ts", "\u{2}".repeat(200)).into_bytes(),
                    ))],
                )
                .unwrap();
        }
        batch.commit().unwrap();
        let mut cursor: Option<String> = None;
        loop {
            let page =
                live_edges_within(&project, "t", &known, cursor.as_deref(), 16 * 1024).unwrap();
            let size = serde_json::to_vec(&page).unwrap().len();
            assert!(size <= 16 * 1024, "{size} bytes");
            match page["next_cursor"].as_str() {
                Some(next) => cursor = Some(next.to_owned()),
                None => break,
            }
        }
        // A task the runtime doesn't have has none.
        let none: std::collections::BTreeSet<String> = Default::default();
        assert_eq!(
            live_edges(&project, "t", &none, None).unwrap()["status"],
            "none"
        );
    }
}

/// ND4: systems a footprint page lists at most, and the files named a system.
pub const FOOTPRINT_SYSTEMS: usize = 50;
pub const FOOTPRINT_FILES: usize = 100;
/// Changed files a footprint reads at most (`project.map.live`'s cap).
const FOOTPRINT_TOTAL: usize = MAX_LIVE_FILES;

/// ND4: a task's footprint, its changed files against the base grouped by the
/// system that owns them, the most changed first: `{status, session,
/// revision, systems: [{owner, added, modified, deleted, files: [[path,
/// status]], files_total}], truncated, next_cursor}`. A file the base holds
/// takes its owner; an added one, the system owning most of the base's files
/// in its nearest folder that has any (`owner: null`: none). Paged by system,
/// `cursor` naming the session's revision (`invalid_cursor` once it moved).
/// `{"status": "none"}` for a task the runtime doesn't have or without an
/// overlay, or a project without a code graph.
pub fn footprint(
    project_dir: &Path,
    session: &str,
    known: &std::collections::BTreeSet<String>,
    cursor: Option<&str>,
) -> Result<Value> {
    footprint_within(project_dir, session, known, cursor, FOOTPRINT_SYSTEMS)
}

/// `footprint` with `per_page` systems a page.
fn footprint_within(
    project_dir: &Path,
    session: &str,
    known: &std::collections::BTreeSet<String>,
    cursor: Option<&str>,
    per_page: usize,
) -> Result<Value> {
    let none = || Ok(json!({"status": "none", "session": session, "systems": []}));
    if !known.contains(session) {
        return none();
    }
    let Some(store) = open(project_dir)? else {
        return none();
    };
    let snapshot = store.conn.unchecked_transaction()?;
    let Some(row) = store
        .sessions()?
        .into_iter()
        .find(|s| s.row.session == session)
    else {
        return none();
    };
    let start = match cursor {
        None => 0,
        Some(cursor) => {
            let (at, index) = parse_cursor(cursor)?;
            if at != row.revision {
                return Err(anyhow::Error::new(MethodError::InvalidCursor).context(format!(
                    "the task's changes moved since this cursor (revision {at}, now {}); start again",
                    row.revision
                )));
            }
            index
        }
    };
    let mut files = store.overlay_files(session, FOOTPRINT_TOTAL + 1)?;
    // FU3 review: the files cut, said apart from the page's other limits.
    let files_cut = files.len() > FOOTPRINT_TOTAL;
    let mut truncated = files_cut;
    files.truncate(FOOTPRINT_TOTAL);
    // Owner by path, an added file's by its nearest folder, cached per folder.
    let mut folders: std::collections::HashMap<Vec<u8>, Option<String>> = Default::default();
    let mut by_owner: BTreeMap<Option<String>, Vec<(Vec<u8>, OverlayStatus)>> = BTreeMap::new();
    for (path, status) in files {
        let owner = match store.owner_of(&path)? {
            Some(held) => held,
            None => {
                // Up from its folder to the first with owned files; every folder
                // on the way keeps the walk's answer (ND4 review: not its own,
                // or a second file in a new folder stopped at its empty one).
                let mut folder = path.clone();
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
                found
            }
        };
        by_owner.entry(owner).or_default().push((path, status));
    }
    // The most changed first, then by owner (unowned last among equals).
    let mut systems: Vec<_> = by_owner.into_iter().collect();
    systems.sort_by(|(a, x), (b, y)| {
        y.len()
            .cmp(&x.len())
            .then((a.is_none(), a).cmp(&(b.is_none(), b)))
    });
    let end = (start + per_page).min(systems.len());
    let page: Vec<Value> = systems[start.min(end)..end]
        .iter()
        .map(|(owner, files)| {
            let count = |s: OverlayStatus| files.iter().filter(|(_, x)| *x == s).count();
            json!({
                "owner": owner,
                "added": count(OverlayStatus::Added),
                "modified": count(OverlayStatus::Modified),
                "deleted": count(OverlayStatus::Deleted),
                "files_total": files.len(),
                "files": files.iter().take(FOOTPRINT_FILES)
                    .map(|(path, status)| json!([String::from_utf8_lossy(path), status.as_str()]))
                    .collect::<Vec<_>>(),
            })
        })
        .collect();
    truncated |= systems
        .iter()
        .any(|(_, files)| files.len() > FOOTPRINT_FILES);
    snapshot.finish()?;
    Ok(json!({
        "status": "complete",
        "session": session,
        "revision": row.revision,
        "systems": page,
        "truncated": truncated,
        "files_limit": files_cut.then_some(FOOTPRINT_TOTAL),
        "next_cursor": (end < systems.len()).then(|| format!("{}:{end}", row.revision)),
    }))
}

#[cfg(test)]
mod footprint_tests {
    use super::*;
    use crate::codegraph::store::{BaseMeta, FileRow, FileStatus, OverlayRow, SessionRow, Status};

    #[test]
    fn a_task_s_changes_are_grouped_by_the_system_owning_them_and_paged() {
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        store
            .begin_base(
                &BaseMeta {
                    extractor: "test".into(),
                    generation: 1,
                    head: String::new(),
                    index_sha256: String::new(),
                    publication_id: "sha256:p".into(),
                },
                "sha256:listing",
            )
            .unwrap();
        let mut batch = store.base_batch().unwrap();
        for (path, owner) in [
            ("core/a.ts", Some("core")),
            ("core/b.ts", Some("core")),
            ("misc/z.ts", None),
            ("web/x.ts", Some("web")),
        ] {
            batch
                .put_file(
                    &FileRow {
                        path: path.as_bytes().to_vec(),
                        owner: owner.map(str::to_owned),
                        language: None,
                        size: 1,
                        lines: None,
                        digest: format!("sha256:{path}"),
                        flags: 0,
                        status: FileStatus::Extracted,
                        stamp: None,
                    },
                    &[],
                )
                .unwrap();
        }
        batch.commit().unwrap();
        store.finish_base(Status::Complete, &[]).unwrap();
        store
            .put_session(&SessionRow {
                session: "t".into(),
                worktree: b"/w".to_vec(),
                head: None,
                merge_base: None,
                live: true,
                listed_at: None,
                tracking_limited: false,
            })
            .unwrap();
        let mut overlay = store.overlay_batch("t").unwrap();
        for (path, status) in [
            ("core/a.ts", OverlayStatus::Modified),
            ("core/new.ts", OverlayStatus::Added),
            ("misc/new.ts", OverlayStatus::Added),
            ("top.ts", OverlayStatus::Added),
            ("web/deep/new.ts", OverlayStatus::Added),
            ("web/deep/two.ts", OverlayStatus::Added),
            ("misc/z.ts", OverlayStatus::Modified),
            ("web/x.ts", OverlayStatus::Deleted),
        ] {
            let deleted = status == OverlayStatus::Deleted;
            overlay
                .put(
                    &OverlayRow {
                        path: path.as_bytes().to_vec(),
                        base_digest: (status != OverlayStatus::Added)
                            .then(|| format!("sha256:{path}")),
                        digest: (!deleted).then(|| "sha256:new".into()),
                        status,
                        size: (!deleted).then_some(1),
                        language: None,
                        observed_at: 1,
                        extracted_at: Some(1),
                        stale: false,
                    },
                    &[],
                )
                .unwrap();
        }
        overlay.commit().unwrap();
        let known: std::collections::BTreeSet<String> = ["t".to_owned()].into();
        let all = footprint(&project, "t", &known, None).unwrap();
        let systems = all["systems"].as_array().unwrap();
        let shape: Vec<(Value, u64, u64, u64)> = systems
            .iter()
            .map(|s| {
                (
                    s["owner"].clone(),
                    s["added"].as_u64().unwrap(),
                    s["modified"].as_u64().unwrap(),
                    s["deleted"].as_u64().unwrap(),
                )
            })
            .collect();
        // An added file takes its folder's system, or the nearest one up with
        // an owner; none up to the root is no system's (last among equals).
        assert_eq!(
            shape,
            [
                (json!("web"), 2, 0, 1),
                (Value::Null, 2, 1, 0),
                (json!("core"), 1, 1, 0),
            ]
        );
        // A second file in a new folder takes the same system as the first (ND4
        // review), and a held file no system owns stays no system's.
        assert_eq!(
            systems[0]["files"],
            json!([
                ["web/deep/new.ts", "added"],
                ["web/deep/two.ts", "added"],
                ["web/x.ts", "deleted"]
            ])
        );
        assert_eq!(
            systems[1]["files"],
            json!([
                ["misc/new.ts", "added"],
                ["misc/z.ts", "modified"],
                ["top.ts", "added"]
            ])
        );
        assert!(all["next_cursor"].is_null());
        // Paged: two systems, then the third.
        let first = footprint_within(&project, "t", &known, None, 2).unwrap();
        assert_eq!(first["systems"].as_array().unwrap().len(), 2);
        let cursor = first["next_cursor"].as_str().unwrap().to_owned();
        let next = footprint_within(&project, "t", &known, Some(&cursor), 2).unwrap();
        assert_eq!(next["systems"][0]["owner"], "core");
        // A task the runtime doesn't have; a cursor the task's changes moved past.
        let none = footprint(&project, "t", &Default::default(), None).unwrap();
        assert_eq!(none["status"], "none");
        let mut more = store.overlay_batch("t").unwrap();
        more.remove(b"top.ts").unwrap();
        more.commit().unwrap();
        let moved = footprint_within(&project, "t", &known, Some(&cursor), 2);
        assert!(moved.is_err());
        // FU3 review: past 10,000 changed files the cut says so on its own
        // (`truncated` also covers a system's 100 files).
        assert!(all["files_limit"].is_null());
        let mut many = store.overlay_batch("t").unwrap();
        for n in 0..10_001 {
            many.put(
                &OverlayRow {
                    path: format!("web/many/f{n:05}.ts").into_bytes(),
                    base_digest: None,
                    digest: Some("sha256:new".into()),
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
        many.commit().unwrap();
        let cut = footprint(&project, "t", &known, None).unwrap();
        assert_eq!(cut["files_limit"], 10_000);
        assert_eq!(cut["truncated"], true);
    }
}

/// LM10: a file's definitions, `[name, kind, line, end_line]` in line order:
/// the base's (`symbols`), and with `session` (a task the runtime has) the
/// task's own when it changed the file (`session_symbols`; absent when it
/// didn't, empty when it deleted it).
///
/// LM10a review: `status` (and `session_status`) is `pending`, with none,
/// while the symbols aren't made for the file's content and this extraction
/// yet (a base pass still running, a delta to come), `complete` otherwise;
/// `limited` (`session_limited`) names what limited them (`too_large`,
/// `time`, `too_many`, `failed`, `not_a_file`). `{"status": "none"}` without
/// a code graph.
pub fn symbols(
    project_dir: &Path,
    path: &str,
    session: Option<&str>,
    known: &std::collections::BTreeSet<String>,
) -> Result<Value> {
    use super::symbols::{made_from, wanted};
    let Some(store) = open(project_dir)? else {
        return Ok(json!({"status": "none", "path": path, "symbols": []}));
    };
    let snapshot = store.conn.unchecked_transaction()?;
    let list = |symbols: Vec<atlas_syntax::symbols::Symbol>| -> Vec<Value> {
        symbols
            .into_iter()
            .map(|s| json!([s.name, s.kind, s.line, s.end_line, s.container]))
            .collect()
    };
    let bytes = path.as_bytes();
    let supported = atlas_syntax::symbols::Language::of(bytes).is_some();
    let tables = store.has_symbols()?;
    let mut reply = json!({"status": "complete", "path": path, "symbols": []});
    if supported {
        if !tables {
            reply["status"] = json!("pending");
        } else if let Some((_, digest)) = store.base_file(bytes)? {
            let source = store.symbol_source(bytes)?;
            if made_from(source.as_ref(), &wanted(Some(&digest))) {
                reply["symbols"] = json!(list(store.symbols_of(bytes)?));
                if let Some(limited) = source.and_then(|s| s.limited) {
                    reply["limited"] = json!(limited);
                }
            } else {
                reply["status"] = json!("pending");
            }
        }
    }
    if let Some(session) = session.filter(|s| known.contains(*s)) {
        // A primary-key lookup (LM10a review).
        if let Some((_, digest)) = store.overlay_row(session, bytes)? {
            reply["session_symbols"] = json!([]);
            reply["session_status"] = json!("complete");
            if supported {
                let source = if tables {
                    store.overlay_symbol_source(session, bytes)?
                } else {
                    None
                };
                if made_from(source.as_ref(), &wanted(digest.as_deref())) {
                    reply["session_symbols"] =
                        json!(list(store.overlay_symbols_of(session, bytes)?));
                    if let Some(limited) = source.and_then(|s| s.limited) {
                        reply["session_limited"] = json!(limited);
                    }
                } else {
                    reply["session_status"] = json!("pending");
                }
            }
        }
    }
    snapshot.finish()?;
    Ok(reply)
}

/// LM10b: changed definitions a reply lists at most, across its files, and
/// paths it lists as pending or limited at most.
pub const SYMBOL_CHANGES: usize = 20_000;
pub const SYMBOL_PATHS: usize = 1_000;
/// The reply's JSON at most (the client's frames are 8 MiB).
const SYMBOL_BYTES: usize = 4 << 20;

/// LM10b: what a task changed in its files' definitions against the base:
/// `{status, session, files: [{path, changes: [[name, kind, line, end_line,
/// change]]}], pending, limited: [[path, limit]], truncated}`. `change` is
/// `added`, `modified` (the task's lines) or `removed` (the base's lines,
/// after the others in each file); files in path order.
pub fn symbol_changes(project_dir: &Path, session: &str) -> Result<Value> {
    let none = || {
        Ok(
            json!({"status": "none", "session": session, "files": [], "pending": [],
                  "limited": [], "truncated": false}),
        )
    };
    let Some(store) = open(project_dir)? else {
        return none();
    };
    if !store.has_symbols()? {
        return Ok(
            json!({"status": "pending", "session": session, "files": [], "pending": [],
                         "limited": [], "truncated": false}),
        );
    }
    let snapshot = store.conn.unchecked_transaction()?;
    let changes = super::symbols::changes(&store, session, SYMBOL_CHANGES)?;
    snapshot.finish()?;
    let mut truncated = changes.truncated
        || changes.pending.len() > SYMBOL_PATHS
        || changes.limited.len() > SYMBOL_PATHS;
    let pending: Vec<Value> = changes
        .pending
        .iter()
        .take(SYMBOL_PATHS)
        .map(|p| json!(String::from_utf8_lossy(p)))
        .collect();
    let limited: Vec<Value> = changes
        .limited
        .iter()
        .take(SYMBOL_PATHS)
        .map(|(p, limit)| json!([String::from_utf8_lossy(p), limit]))
        .collect();
    let mut bytes = serde_json::to_vec(&pending)?.len() + serde_json::to_vec(&limited)?.len() + 256;
    let mut files = Vec::new();
    for (path, changed) in changes.files {
        let entry = json!({
            "path": String::from_utf8_lossy(&path),
            "changes": changed.into_iter()
                .map(|(s, change)| json!([s.name, s.kind, s.line, s.end_line, change.as_str(), s.container]))
                .collect::<Vec<_>>(),
        });
        let size = serde_json::to_vec(&entry)?.len() + 1;
        if bytes + size > SYMBOL_BYTES {
            truncated = true;
            break;
        }
        bytes += size;
        files.push(entry);
    }
    Ok(json!({
        "status": "complete",
        "session": session,
        "files": files,
        "pending": pending,
        "limited": limited,
        "truncated": truncated,
    }))
}
