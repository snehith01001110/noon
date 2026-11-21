//! PA3: the files other live tasks changed that one task's changes depend
//! on, one import deep, in both directions, from each task's own edges (its
//! overlay's): a file it changed imports a file another changed, or a file
//! another changed imports one it changed. A path both changed is a shared
//! path, said elsewhere, and is left out. Two indexed statements.

use super::store::Store;
use anyhow::Result;
use std::collections::BTreeSet;

/// One dependency between this task's changes and another task's.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Depends {
    /// The other task.
    pub other: String,
    /// The file the other task changed.
    pub theirs: Vec<u8>,
    /// The file this task changed.
    pub mine: Vec<u8>,
    /// `imports`: `mine` imports `theirs`; `imported_by`: `theirs` imports
    /// `mine`.
    pub direction: &'static str,
    /// Whether the import is only likely (the code graph's `likely` edges).
    pub likely: bool,
}

pub fn depends(
    store: &Store,
    session: &str,
    others: &BTreeSet<String>,
    limit: usize,
) -> Result<Vec<Depends>> {
    let mut out = BTreeSet::new();
    // PA3 review: the other live tasks are kept in SQL, before the LIMIT, so
    // ended tasks' kept overlays can't crowd them out.
    let live = serde_json::to_string(others)?;
    let mut imports = store.conn.prepare_cached(
        "SELECT e.source, e.target, e.confidence, o.session FROM overlay_edges e
         JOIN overlays o ON o.path = e.target
         WHERE e.session = ?1 AND e.kind = 'imports' AND e.target IS NOT NULL AND o.session != ?1
           AND o.session IN (SELECT value FROM json_each(?3))
           AND NOT EXISTS (SELECT 1 FROM overlays m WHERE m.session = ?1 AND m.path = e.target)
         ORDER BY e.target, e.source LIMIT ?2",
    )?;
    let rows = imports.query_map(rusqlite::params![session, (limit * 4) as i64, live], |r| {
        Ok((
            r.get::<_, Vec<u8>>(0)?,
            r.get::<_, Vec<u8>>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, String>(3)?,
        ))
    })?;
    for row in rows {
        let (mine, theirs, confidence, other) = row?;
        if others.contains(&other) {
            out.insert(Depends {
                other,
                theirs,
                mine,
                direction: "imports",
                likely: confidence == "likely",
            });
        }
    }
    let mut importers = store.conn.prepare_cached(
        "SELECT e.session, e.source, e.target, e.confidence FROM overlay_edges e
         JOIN overlays m ON m.session = ?1 AND m.path = e.target
         WHERE e.session != ?1 AND e.kind = 'imports'
           AND e.session IN (SELECT value FROM json_each(?3))
           AND NOT EXISTS (SELECT 1 FROM overlays s WHERE s.session = ?1 AND s.path = e.source)
         ORDER BY e.source, e.target LIMIT ?2",
    )?;
    let rows = importers.query_map(rusqlite::params![session, (limit * 4) as i64, live], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, Vec<u8>>(1)?,
            r.get::<_, Vec<u8>>(2)?,
            r.get::<_, String>(3)?,
        ))
    })?;
    for row in rows {
        let (other, theirs, mine, confidence) = row?;
        if others.contains(&other) {
            out.insert(Depends {
                other,
                theirs,
                mine,
                direction: "imported_by",
                likely: confidence == "likely",
            });
        }
    }
    Ok(out.into_iter().take(limit).collect())
}
