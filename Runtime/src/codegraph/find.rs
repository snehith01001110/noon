//! KB4: definitions by name, for Go to Definition and the symbol lists.
//!
//! - `find` reads the project's index (`symbols`, by its index on names): one
//!   name exactly, or the names a few typed letters are in, best first. A
//!   task's own definitions take the place of the base's in the files it
//!   changed. On the inspection lane, through a read-only connection, one
//!   snapshot per request.
//! - `outline` reads the definitions out of text the app holds, saved or not;
//!   it touches no file and needs no index.
use super::query::open;
use super::store::Store;
use anyhow::{bail, Result};
use atlas_syntax::symbols::{definitions, Language};
use base64::{engine::general_purpose::STANDARD, Engine};
use rusqlite::params;
use serde_json::{json, Value};
use std::cmp::Reverse;
use std::collections::{BTreeSet, HashSet};
use std::path::Path;
use std::time::{Duration, Instant};

/// `hello`'s capability for `project.symbols.find` and `files.symbols`.
pub const CAPABILITY: &str = "symbols_find_v1";
pub const DEFAULT_LIMIT: usize = 50;
pub const MAX_LIMIT: usize = 200;
const QUERY_BYTES: usize = 256;
/// A longer name (generated code) isn't offered for typed letters.
const NAME_BYTES: usize = 512;
/// Definitions read for one request; past it, `truncated`.
const ROWS: usize = 20_000;
/// Reading names stops after this; then `truncated`.
const TIME: Duration = Duration::from_secs(3);

pub struct Query {
    pub text: String,
    /// The name exactly, case included; else typed letters, as Go to File's.
    pub exact: bool,
    pub session: Option<String>,
    /// The file asked from: its language's definitions, the nearest first.
    pub near: Option<String>,
    pub limit: usize,
}

struct Found {
    score: i64,
    path: Vec<u8>,
    name: String,
    kind: String,
    line: i64,
    end_line: i64,
    container: Option<String>,
}

/// Languages that use each other's definitions.
fn family(path: &[u8]) -> Option<u8> {
    Some(match Language::of(path)? {
        Language::JavaScript | Language::TypeScript | Language::Tsx => 0,
        Language::Java | Language::Kotlin => 1,
        Language::Python => 2,
        Language::Go => 3,
        Language::Rust => 4,
        Language::Swift => 5,
    })
}

/// How far `path` is from `near`: 0 for the file itself, then by the folders
/// to leave and to enter.
fn distance(near: &[u8], path: &[u8]) -> usize {
    if near == path {
        return 0;
    }
    let folders = |p: &[u8]| -> Vec<Vec<u8>> {
        let mut parts: Vec<Vec<u8>> = p.split(|b| *b == b'/').map(<[u8]>::to_vec).collect();
        parts.pop();
        parts
    };
    let (a, b) = (folders(near), folders(path));
    let shared = a.iter().zip(&b).take_while(|(x, y)| x == y).count();
    1 + a.len() + b.len() - 2 * shared
}

/// `{status, matches: [{id, path, name, kind, line, end_line, container}],
/// truncated}`. `status` is `none` without an index, `pending` when nothing
/// matched and the index isn't whole yet, else `complete`.
pub fn find(project_dir: &Path, query: &Query, known: &BTreeSet<String>) -> Result<Value> {
    if query.limit == 0 || query.limit > MAX_LIMIT {
        bail!("limit must be between 1 and {MAX_LIMIT}");
    }
    let wanted: Vec<u8> = query
        .text
        .bytes()
        .filter(|b| !b.is_ascii_whitespace())
        .map(|b| b.to_ascii_lowercase())
        .collect();
    if wanted.is_empty() || query.text.len() > QUERY_BYTES || query.text.contains('\0') {
        bail!("query must be 1-{QUERY_BYTES} bytes");
    }
    let empty = |status: &str| json!({"status": status, "matches": [], "truncated": false});
    let Some(store) = open(project_dir)? else {
        return Ok(empty("none"));
    };
    if !store.has_symbols()? {
        return Ok(empty("pending"));
    }
    let snapshot = store.conn.unchecked_transaction()?;
    let session = query.session.as_deref().filter(|s| known.contains(*s));
    let score = |name: &str| -> Option<i64> {
        if query.exact {
            (name == query.text).then_some(0)
        } else if name.len() > NAME_BYTES {
            None
        } else {
            crate::files::find_score(&wanted, name.as_bytes())
        }
    };
    let mut truncated = false;
    let (mut found, hidden) = match session {
        Some(session) => own(&store, session, &score)?,
        None => Default::default(),
    };
    let names = if query.exact {
        vec![(0, query.text.clone())]
    } else {
        names(&store, &score, query.limit, &mut truncated)?
    };
    let mut rows = 0;
    let mut statement = store.conn.prepare_cached(
        "SELECT f.path, s.kind, s.line, s.end_line, s.container FROM symbols s
         JOIN files f ON f.id = s.file WHERE s.name = ?1 LIMIT ?2",
    )?;
    let mut shown = 0;
    for (score, name) in names {
        // Every definition of the names shown, so that the nearest come first.
        if shown >= query.limit || rows >= ROWS {
            truncated = true;
            break;
        }
        let mut read = statement.query(params![name, (ROWS - rows) as i64])?;
        while let Some(row) = read.next()? {
            rows += 1;
            let path: Vec<u8> = row.get(0)?;
            if hidden.contains(&path) {
                continue;
            }
            shown += 1;
            found.push(Found {
                score,
                path,
                name: name.clone(),
                kind: row.get(1)?,
                line: row.get(2)?,
                end_line: row.get(3)?,
                container: row.get(4)?,
            });
        }
    }
    if rows >= ROWS {
        truncated = true;
    }
    drop(statement);
    let near = query.near.as_deref().map(str::as_bytes);
    if let Some(wanted) = near.and_then(family).filter(|_| query.exact) {
        // A name of another language is only offered when this one has none.
        if found.iter().any(|f| family(&f.path) == Some(wanted)) {
            found.retain(|f| family(&f.path) == Some(wanted));
        }
    }
    found.sort_by_cached_key(|f| {
        (
            Reverse(f.score),
            f.name.len(),
            f.name.clone(),
            near.map_or(0, |near| distance(near, &f.path)),
            f.path.clone(),
            f.line,
        )
    });
    if found.len() > query.limit {
        truncated = true;
        found.truncate(query.limit);
    }
    let status = if found.is_empty() && !whole(&store)? {
        "pending"
    } else {
        "complete"
    };
    snapshot.finish()?;
    let matches: Vec<Value> = found
        .into_iter()
        .map(|f| {
            json!({"id": STANDARD.encode(&f.path), "path": String::from_utf8_lossy(&f.path),
                   "name": f.name, "kind": f.kind, "line": f.line, "end_line": f.end_line,
                   "container": f.container})
        })
        .collect();
    Ok(json!({"status": status, "matches": matches, "truncated": truncated}))
}

/// A task's own definitions that match, and the files whose definitions are
/// its own (the base's there don't count, also in a file it deleted). A file
/// whose definitions aren't made yet keeps the base's meanwhile.
fn own(
    store: &Store,
    session: &str,
    score: &dyn Fn(&str) -> Option<i64>,
) -> Result<(Vec<Found>, HashSet<Vec<u8>>)> {
    let mut made = store
        .conn
        .prepare_cached("SELECT path FROM overlay_symbol_files WHERE session = ?1")?;
    let hidden = made
        .query_map([session], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    let mut statement = store.conn.prepare_cached(
        "SELECT path, name, kind, line, end_line, container FROM overlay_symbols WHERE session = ?1",
    )?;
    let mut rows = statement.query([session])?;
    let mut found = Vec::new();
    while let Some(row) = rows.next()? {
        let name: String = row.get(1)?;
        let Some(score) = score(&name) else {
            continue;
        };
        found.push(Found {
            score,
            path: row.get(0)?,
            name,
            kind: row.get(2)?,
            line: row.get(3)?,
            end_line: row.get(4)?,
            container: row.get(5)?,
        });
    }
    Ok((found, hidden))
}

/// The base's best names, read from the index on names alone.
fn names(
    store: &Store,
    score: &dyn Fn(&str) -> Option<i64>,
    limit: usize,
    truncated: &mut bool,
) -> Result<Vec<(i64, String)>> {
    let stop = Instant::now() + TIME;
    // More than are shown: a task may have changed every file that has one.
    let keep = limit * 4;
    let order = |a: &(i64, String), b: &(i64, String)| {
        b.0.cmp(&a.0)
            .then_with(|| a.1.len().cmp(&b.1.len()))
            .then_with(|| a.1.cmp(&b.1))
    };
    let mut best: Vec<(i64, String)> = Vec::new();
    let mut statement = store
        .conn
        .prepare_cached("SELECT DISTINCT name FROM symbols INDEXED BY symbols_name")?;
    let mut rows = statement.query([])?;
    let mut read = 0usize;
    while let Some(row) = rows.next()? {
        read += 1;
        if read.is_multiple_of(4_096) && Instant::now() >= stop {
            *truncated = true;
            break;
        }
        let name = row.get_ref(0)?.as_str()?;
        if let Some(score) = score(name) {
            best.push((score, name.to_owned()));
            if best.len() >= keep * 2 {
                best.sort_by(order);
                best.truncate(keep);
            }
        }
    }
    best.sort_by(order);
    best.truncate(keep);
    Ok(best)
}

/// Whether every file of a language with definitions has had them read.
fn whole(store: &Store) -> Result<bool> {
    let mut statement = store.conn.prepare_cached(
        "SELECT f.path FROM files f LEFT JOIN symbol_files s ON s.file = f.id
         WHERE s.file IS NULL OR s.digest <> f.digest",
    )?;
    let mut rows = statement.query([])?;
    while let Some(row) = rows.next()? {
        if Language::of(row.get_ref(0)?.as_blob()?).is_some() {
            return Ok(false);
        }
    }
    Ok(true)
}

/// `files.symbols`: `content`'s definitions, `[name, kind, line, end_line,
/// container]` in line order; `path` says its language. `{"status":
/// "unsupported"}` for a language without any.
pub fn outline(path: &str, content: &str) -> Value {
    let Some(language) = Language::of(path.as_bytes()) else {
        return json!({"status": "unsupported", "symbols": []});
    };
    let mut found = definitions(language, content.as_bytes());
    found.symbols.sort_by_key(|s| s.line);
    let symbols: Vec<Value> = found
        .symbols
        .iter()
        .map(|s| json!([s.name, s.kind, s.line, s.end_line, s.container]))
        .collect();
    let mut reply = json!({"status": "complete", "symbols": symbols});
    if let Some(limit) = found.limit {
        reply["limited"] = json!(limit.as_str());
    }
    reply
}
