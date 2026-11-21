//! PA1: which of one task's files a merge touched, from the task's overlay
//! and the import edges, one import deep (as CO2's `facts::near`).

use super::store::Store;
use anyhow::Result;
use rusqlite::params;
use std::collections::BTreeSet;

/// The merged files that matter to one task, each in path order.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Touched {
    /// Files the task changed that the merge changed too.
    pub changed: Vec<Vec<u8>>,
    /// Merged files that a file the task changed imports.
    pub imports: Vec<Vec<u8>>,
    /// Merged files that import a file the task changed.
    pub imported_by: Vec<Vec<u8>>,
}

/// At most this many of the task's changed files are followed to their
/// importers (each one indexed statement).
const FOLLOWED: usize = 500;

pub fn touched(store: &Store, session: &str, merged: &BTreeSet<Vec<u8>>) -> Result<Touched> {
    let mut out = Touched::default();
    if merged.is_empty() {
        return Ok(out);
    }
    let mine: Vec<Vec<u8>> = store
        .conn
        .prepare_cached("SELECT path FROM overlays WHERE session = ?1 ORDER BY path")?
        .query_map([session], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    let own: BTreeSet<&Vec<u8>> = mine.iter().collect();
    out.changed = mine
        .iter()
        .filter(|p| merged.contains(*p))
        .cloned()
        .collect();
    let imported: BTreeSet<Vec<u8>> = store
        .conn
        .prepare_cached(
            "SELECT DISTINCT target FROM overlay_edges
             WHERE session = ?1 AND kind = 'imports' AND target IS NOT NULL",
        )?
        .query_map([session], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    out.imports = imported
        .into_iter()
        .filter(|t| merged.contains(t) && !own.contains(t))
        .collect();
    let mut importers = store.conn.prepare_cached(
        "SELECT DISTINCT f.path FROM file_edges e JOIN files f ON f.id = e.source
         WHERE e.target = ?1 AND e.kind = 'imports'",
    )?;
    let mut by = BTreeSet::new();
    for path in mine.iter().take(FOLLOWED) {
        for source in importers.query_map(params![path], |r| r.get::<_, Vec<u8>>(0))? {
            let source = source?;
            if merged.contains(&source) && !own.contains(&source) {
                by.insert(source);
            }
        }
    }
    out.imported_by = by.into_iter().collect();
    Ok(out)
}
