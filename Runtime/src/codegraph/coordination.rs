//! CO1: where tasks' changes meet, from their overlays in the code graph.
//!
//! - **Path overlap:** the same path changed by two tasks (in their overlays:
//!   added, modified or deleted against the base). Not a merge verdict: two
//!   tasks can change one file without conflicting, and a forecast (CO3) says
//!   more.
//! - **`delete_modify`:** a path one task deleted and another added or
//!   modified, a warning for both.
//!
//! - **Dependency overlap (CO2):** a file one task changed that depends on a
//!   file another task changed, through imports to depth N (2 by default, 3
//!   at most), in the dependent task's view: the base's edges, its own changed
//!   files' edges in place of theirs ([`dependencies`]). One evidence chain
//!   each (`b.ts` imports `x.ts` imports `a.ts`).
//!
//! The indexer child counts what live tasks share after each delta that
//! changes an overlay ([`counts`], shared paths only), for `activity.read`'s
//! `coordination`;
//! `project.coordination.read` reads it in full ([`read`]) on the inspection
//! lane. Both compare overlays, so tasks are compared as changed against the
//! same base: the project checkout's files as of its newest full map (its
//! working tree, not its HEAD).

use super::store::Store;
use anyhow::Result;
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::Path;

/// CO2: how far a dependency is followed, by default and at most.
pub const DEFAULT_DEPTH: usize = 2;
pub const MAX_DEPTH: usize = 3;
/// CO2: files one changed file's walk visits at most, and edges one read
/// looks at across its walks (past them, `dependencies_truncated`): about a
/// second at most (10 tasks of 5,000 changed files each).
const MAX_VISITED: usize = 10_000;
const MAX_WORK: usize = 2_000_000;

/// Paths shown for one pair or warning, in path order.
pub const TOP_PATHS: usize = 16;
/// Pairs one read returns at most, the most shared paths first.
pub const MAX_PAIRS: usize = 200;
/// A read's JSON stays under this.
pub const MAX_BYTES: usize = 1024 * 1024;
/// Warnings shown per task, the largest first (CO1 review); `warnings_total`
/// counts them all.
pub const MAX_WARNINGS: usize = 16;
/// The share of a read's budget its tasks may take, so its pairs keep room:
/// past it, a task's warnings lose their paths, then go (CO1 review).
const TASK_BYTES: usize = MAX_BYTES / 2;

/// One path two tasks share, and how each changed it.
struct Shared {
    a: String,
    b: String,
    path: Vec<u8>,
    a_deleted: bool,
    b_deleted: bool,
}

/// Every path two tasks of `sessions` (all, when None) both changed, the
/// first of each pair before the second in session order.
fn shared(store: &Store, sessions: Option<&BTreeSet<String>>) -> Result<Vec<Shared>> {
    let mut statement = store.conn.prepare(
        "SELECT a.session, b.session, a.path, a.status = 'deleted', b.status = 'deleted'
         FROM overlays a JOIN overlays b ON b.path = a.path AND b.session > a.session
         ORDER BY a.session, b.session, a.path",
    )?;
    let rows = statement.query_map([], |r| {
        Ok(Shared {
            a: r.get(0)?,
            b: r.get(1)?,
            path: r.get(2)?,
            a_deleted: r.get(3)?,
            b_deleted: r.get(4)?,
        })
    })?;
    let mut out = Vec::new();
    for row in rows {
        let row = row?;
        if sessions.is_none_or(|s| s.contains(&row.a) && s.contains(&row.b)) {
            out.push(row);
        }
    }
    Ok(out)
}

/// One pair's shared paths: how many, the first in path order, and how many
/// one deleted and the other changed.
#[derive(Default)]
struct Pair {
    count: usize,
    top: Vec<Vec<u8>>,
    delete_modify: Vec<(bool, Vec<u8>)>,
}

fn pairs(shared: Vec<Shared>) -> BTreeMap<(String, String), Pair> {
    let mut pairs: BTreeMap<(String, String), Pair> = BTreeMap::new();
    for s in shared {
        let pair = pairs.entry((s.a, s.b)).or_default();
        pair.count += 1;
        if pair.top.len() < TOP_PATHS {
            pair.top.push(s.path.clone());
        }
        if s.a_deleted != s.b_deleted {
            // `true`: the first task deleted it.
            pair.delete_modify.push((s.a_deleted, s.path));
        }
    }
    pairs
}

/// What the live tasks share: (pairs, warnings), a `delete_modify` pair being
/// a warning for each of its two tasks. The indexer child's, after a delta:
/// counted in SQL over the live tasks' rows only (CO1 review).
const COUNTS: &str = "WITH live(session, path, deleted) AS MATERIALIZED (
         SELECT o.session, o.path, o.status = 'deleted'
         -- CROSS JOIN keeps this order: the live tasks, then their rows.
         FROM overlay_sessions s CROSS JOIN overlays o ON o.session = s.session
         WHERE s.live = 1)
     SELECT coalesce(sum(a.deleted != b.deleted), 0)
     FROM live a JOIN live b ON b.path = a.path AND b.session > a.session
     GROUP BY a.session, b.session";

pub fn counts(store: &Store) -> Result<(usize, usize)> {
    // RB3 (CO1 review): only live tasks' rows, gathered first, so ended
    // tasks sharing the same paths cost nothing (130 ms with 18 of them
    // sharing 10,000 paths with 2 live ones, before).
    let mut statement = store.conn.prepare_cached(COUNTS)?;
    let (mut pairs, mut warned) = (0, 0);
    for delete_modify in statement.query_map([], |r| r.get::<_, i64>(0))? {
        pairs += 1;
        if delete_modify? > 0 {
            warned += 1;
        }
    }
    Ok((pairs, warned * 2))
}

/// CO2: one file a task changed that depends on a file another task changed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Dependency {
    /// The task whose changed file depends on the other's.
    pub dependent: String,
    pub file: Vec<u8>,
    /// The task that changed what it depends on, and that file.
    pub changed_by: String,
    pub depends_on: Vec<u8>,
    /// The chain from `file` to `depends_on`, both included.
    pub via: Vec<Vec<u8>>,
}

/// Paths as small ids for one read (CO2 review: every walk's state is held at
/// once).
#[derive(Default)]
struct Paths {
    ids: HashMap<Vec<u8>, u32>,
    paths: Vec<Vec<u8>>,
}

impl Paths {
    fn id(&mut self, path: Vec<u8>) -> u32 {
        if let Some(id) = self.ids.get(&path) {
            return *id;
        }
        let id = self.paths.len() as u32;
        self.ids.insert(path.clone(), id);
        self.paths.push(path);
        id
    }
    fn path(&self, id: u32) -> &[u8] {
        &self.paths[id as usize]
    }
}

/// A task's changed paths (true: deleted) and its own changed files' outgoing
/// import edges (targets), by source.
struct View {
    changed: BTreeMap<u32, bool>,
    imports: HashMap<u32, Vec<u32>>,
}

fn view(store: &Store, session: &str, paths: &mut Paths) -> Result<View> {
    let mut changed = BTreeMap::new();
    let mut statement = store
        .conn
        .prepare_cached("SELECT path, status = 'deleted' FROM overlays WHERE session = ?1")?;
    for row in statement.query_map([session], |r| {
        Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, bool>(1)?))
    })? {
        let (path, deleted) = row?;
        changed.insert(paths.id(path), deleted);
    }
    let mut imports: HashMap<u32, Vec<u32>> = HashMap::new();
    let mut statement = store.conn.prepare_cached(
        "SELECT source, target FROM overlay_edges
         WHERE session = ?1 AND target IS NOT NULL AND kind = 'imports'",
    )?;
    for row in statement.query_map([session], |r| {
        Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, Vec<u8>>(1)?))
    })? {
        let (source, target) = row?;
        let (source, target) = (paths.id(source), paths.id(target));
        imports.entry(source).or_default().push(target);
    }
    Ok(View { changed, imports })
}

/// The base's import targets of a file, read once per read.
fn base_imports<'a>(
    store: &Store,
    known: &'a mut HashMap<u32, Vec<u32>>,
    paths: &mut Paths,
    source: u32,
) -> Result<&'a [u32]> {
    if let std::collections::hash_map::Entry::Vacant(entry) = known.entry(source) {
        let mut statement = store.conn.prepare_cached(
            "SELECT e.target FROM file_edges e JOIN files f ON f.id = e.source
             WHERE f.path = ?1 AND e.kind = 'imports' AND e.target IS NOT NULL",
        )?;
        let targets = statement
            .query_map([paths.path(source)], |r| r.get::<_, Vec<u8>>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        entry.insert(targets.into_iter().map(|t| paths.id(t)).collect());
    }
    Ok(&known[&source])
}

/// One changed file's walk: the files it reached (with the one it was reached
/// from, for the chain), the level to expand next, and the changers found.
struct Walk {
    dependent: usize,
    seed: u32,
    parent: HashMap<u32, u32>,
    visited: HashSet<u32>,
    frontier: Vec<u32>,
    reached: BTreeSet<usize>,
    done: bool,
}

/// CO2: the files each task of `sessions` changed that depend, through
/// imports to `depth`, on a file another task changed (deleted or not), in
/// the dependent task's view: the base's edges, its own changed files' edges
/// in place of theirs, nothing of what it deleted. One entry per (dependent
/// file, changer), with the shortest chain; a file the dependent changed too is
/// a shared path, not a dependency, though its walk goes on through it.
///
/// Walked forwards from each changed file of the dependent (CO2 review: a file
/// imports a few others, so a hub's many importers cost nothing), every walk
/// one level at a time (the review of the repair): a cut only ever loses the
/// deepest level reached, so a deeper read finds everything a shallower one
/// does. The budget counts the edges looked at. `sessions` in the order to walk
/// them (live tasks first); true when a bound cut a walk short.
pub fn dependencies(
    store: &Store,
    sessions: &[String],
    depth: usize,
) -> Result<(Vec<Dependency>, bool)> {
    dependencies_within(store, sessions, depth, MAX_WORK)
}

/// `dependencies` looking at `budget` edges at most.
fn dependencies_within(
    store: &Store,
    sessions: &[String],
    depth: usize,
    budget: usize,
) -> Result<(Vec<Dependency>, bool)> {
    let depth = depth.clamp(1, MAX_DEPTH);
    let mut paths = Paths::default();
    let mut views = Vec::new();
    for session in sessions {
        views.push(view(store, session, &mut paths)?);
    }
    // Who changed each path.
    let mut changers: HashMap<u32, Vec<usize>> = HashMap::new();
    for (index, view) in views.iter().enumerate() {
        for path in view.changed.keys() {
            changers.entry(*path).or_default().push(index);
        }
    }
    let mut walks: Vec<Walk> = Vec::new();
    for (index, view) in views.iter().enumerate() {
        for (seed, deleted) in &view.changed {
            if !deleted {
                walks.push(Walk {
                    dependent: index,
                    seed: *seed,
                    parent: HashMap::new(),
                    visited: HashSet::from([*seed]),
                    frontier: vec![*seed],
                    reached: BTreeSet::new(),
                    done: false,
                });
            }
        }
    }
    let mut known: HashMap<u32, Vec<u32>> = HashMap::new();
    let mut found = Vec::new();
    let mut work = 0usize;
    let mut cut = false;
    'levels: for _ in 0..depth {
        for walk in walks.iter_mut().filter(|w| !w.done) {
            let theirs = &views[walk.dependent];
            let mut next = Vec::new();
            for node in std::mem::take(&mut walk.frontier) {
                let targets: Vec<u32> = match theirs.changed.get(&node) {
                    Some(true) => Vec::new(),
                    Some(false) => theirs.imports.get(&node).cloned().unwrap_or_default(),
                    None => base_imports(store, &mut known, &mut paths, node)?.to_vec(),
                };
                for target in targets {
                    work += 1;
                    if work > budget {
                        cut = true;
                        break 'levels;
                    }
                    let own = theirs.changed.get(&target);
                    if own == Some(&true) || !walk.visited.insert(target) {
                        continue;
                    }
                    if walk.visited.len() > MAX_VISITED {
                        cut = true;
                        walk.done = true;
                        break;
                    }
                    walk.parent.insert(target, node);
                    next.push(target);
                    if own.is_some() {
                        continue;
                    }
                    for &changer in changers.get(&target).into_iter().flatten() {
                        if changer == walk.dependent || !walk.reached.insert(changer) {
                            continue;
                        }
                        let mut via = vec![target];
                        while let Some(up) = walk.parent.get(via.last().expect("not empty")) {
                            via.push(*up);
                        }
                        via.reverse();
                        found.push(Dependency {
                            dependent: sessions[walk.dependent].clone(),
                            file: paths.path(walk.seed).to_vec(),
                            changed_by: sessions[changer].clone(),
                            depends_on: paths.path(target).to_vec(),
                            via: via.into_iter().map(|id| paths.path(id).to_vec()).collect(),
                        });
                    }
                }
                if walk.done {
                    break;
                }
            }
            if walk.done {
                walk.frontier.clear();
            } else {
                walk.frontier = next;
                walk.done = walk.frontier.is_empty();
            }
        }
    }
    Ok((found, cut))
}

fn lossy(path: &[u8]) -> String {
    String::from_utf8_lossy(path).into_owned()
}

/// `project.coordination.read`: the tasks the runtime has (`known`), each with
/// its overlay's counts and warnings, and every pair of them that shares a
/// path or a dependency (CO2, to `depth`). `{"status": "none"}` while the
/// project has no code graph.
/// CO6 review: definitions a read compares at most, both sides counted.
pub const SYMBOL_ROWS: usize = 500_000;

/// `symbols`: list the definitions pairs share (CO6); a forecast's read,
/// which needs only the pairs, doesn't.
pub fn read(
    project_dir: &Path,
    known: &BTreeSet<String>,
    depth: usize,
    symbols: bool,
) -> Result<Value> {
    let Some(store) = super::query::open(project_dir)? else {
        return Ok(json!({"status": "none", "tasks": [], "pairs": []}));
    };
    let snapshot = store.conn.unchecked_transaction()?;
    let sessions: Vec<_> = store
        .sessions()?
        .into_iter()
        .filter(|s| known.contains(&s.row.session))
        .collect();
    let live: BTreeMap<String, bool> = sessions
        .iter()
        .map(|s| (s.row.session.clone(), s.row.live))
        .collect();
    let mut by_task: BTreeMap<String, Vec<(usize, Value)>> = BTreeMap::new();
    let shared_rows = shared(&store, Some(&known.clone()))?;
    // CO6: each task's paths another task also changed.
    let mut shared_paths: BTreeMap<String, BTreeSet<Vec<u8>>> = BTreeMap::new();
    for row in shared_rows
        .iter()
        .filter(|r| symbols && live.get(&r.a) == Some(&true) && live.get(&r.b) == Some(&true))
    {
        for session in [&row.a, &row.b] {
            shared_paths
                .entry(session.clone())
                .or_default()
                .insert(row.path.clone());
        }
    }
    let mut listed = pairs(shared_rows)
        .into_iter()
        .filter(|((a, b), _)| live.contains_key(a) && live.contains_key(b))
        .collect::<Vec<_>>();
    // The warnings, for both tasks of a pair.
    for ((a, b), pair) in &listed {
        if pair.delete_modify.is_empty() {
            continue;
        }
        let deleted_by_a = pair.delete_modify.iter().filter(|(by_a, _)| *by_a).count();
        let count = pair.delete_modify.len();
        let all: Vec<String> = pair
            .delete_modify
            .iter()
            .take(TOP_PATHS)
            .map(|(_, p)| lossy(p))
            .collect();
        for (task, other) in [(a, b), (b, a)] {
            by_task.entry(task.clone()).or_default().push((
                count,
                json!({
                    "kind": "delete_modify",
                    "other": other,
                    "count": count,
                    // How many of them this task deleted (the rest it changed
                    // where the other deleted).
                    "deleted": if task == a { deleted_by_a } else { count - deleted_by_a },
                    "paths": all,
                }),
            ));
        }
    }
    // CO2: dependencies between the known tasks, by unordered pair; a pair that
    // shares only dependencies is listed too.
    // Live tasks walk first (CO2 review): a cut falls on ended ones.
    let mut ids: Vec<String> = sessions.iter().map(|s| s.row.session.clone()).collect();
    ids.sort_by_key(|id| !live[id]);
    let (found, dependencies_truncated) = dependencies(&store, &ids, depth)?;
    let mut by_pair: BTreeMap<(String, String), Vec<Dependency>> = BTreeMap::new();
    for d in found {
        let key = if d.dependent < d.changed_by {
            (d.dependent.clone(), d.changed_by.clone())
        } else {
            (d.changed_by.clone(), d.dependent.clone())
        };
        by_pair.entry(key).or_default().push(d);
    }
    // Each pair's shortest chains first, either way (CO2 review).
    for list in by_pair.values_mut() {
        list.sort_by(|x, y| {
            (x.via.len(), &x.file, &x.depends_on).cmp(&(y.via.len(), &y.file, &y.depends_on))
        });
    }
    for key in by_pair.keys() {
        if !listed.iter().any(|(k, _)| k == key) {
            listed.push((key.clone(), Pair::default()));
        }
    }
    // Pairs of running tasks first (TR1: a cut falls on ended ones), then
    // the most shared paths, the most dependencies, and the tasks' order.
    let dependency_count = |key: &(String, String)| by_pair.get(key).map_or(0, Vec::len);
    let both_live = |key: &(String, String)| live[&key.0] && live[&key.1];
    listed.sort_by(|x, y| {
        both_live(&y.0)
            .cmp(&both_live(&x.0))
            .then_with(|| y.1.count.cmp(&x.1.count))
            .then_with(|| dependency_count(&y.0).cmp(&dependency_count(&x.0)))
            .then_with(|| x.0.cmp(&y.0))
    });
    // TR1: room for what the cut leaves out, said after the pairs: each
    // task's count, and the pairs of running tasks by name.
    let mut bytes = 1024
        + 32 * sessions.len()
        + listed
            .iter()
            .filter(|(key, _)| both_live(key))
            // `{"a":…,"b":…}` and room for a forecast's outcome (annotate).
            .map(|((a, b), _)| a.len() + b.len() + 96)
            .sum::<usize>();
    let mut tasks = Vec::new();
    let mut truncated = false;
    for session in &sessions {
        let id = &session.row.session;
        let counts: (i64, i64, i64, i64) = store.conn.query_row(
            "SELECT count(*), coalesce(sum(status = 'added'), 0), coalesce(sum(status = 'modified'), 0),
                    coalesce(sum(status = 'deleted'), 0)
             FROM overlays WHERE session = ?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )?;
        let mut warnings = by_task.remove(id).unwrap_or_default();
        let total = warnings.len();
        // The largest first (stable: then in the pairs' order).
        warnings.sort_by(|x, y| y.0.cmp(&x.0));
        warnings.truncate(MAX_WARNINGS);
        let warnings: Vec<Value> = warnings.into_iter().map(|(_, w)| w).collect();
        let mut task = json!({
            "session": id,
            "live": session.row.live,
            "overlay": {
                "files": counts.0, "added": counts.1, "modified": counts.2, "deleted": counts.3,
                "stale": store.stale_rows(id)?,
                "tracking_limited": session.row.tracking_limited,
                "revision": session.revision,
                // TR1b: changed files whose imports aren't followed.
                "edges_unresolved": session.edges_unresolved,
            },
            "warnings": warnings,
            "warnings_total": total,
        });
        let mut size = serde_json::to_vec(&task)?.len() + 1;
        if bytes + size > TASK_BYTES {
            // Past the tasks' share: the warnings without their paths, then none.
            truncated = true;
            if let Some(list) = task["warnings"].as_array_mut() {
                for warning in list.iter_mut() {
                    warning["paths"] = json!([]);
                }
            }
            size = serde_json::to_vec(&task)?.len() + 1;
            if bytes + size > TASK_BYTES {
                task["warnings"] = json!([]);
                size = serde_json::to_vec(&task)?.len() + 1;
            }
        }
        bytes += size;
        tasks.push(task);
    }
    // CO6: the definitions each running task changed (LM10b) in the paths it
    // shares with another, by their names within what they're defined in
    // (`A.__init__`, `Foo.new`); a pair's shared ones are those both changed.
    // Only shared paths are compared, within `SYMBOL_ROWS` definitions read
    // (CO6 review), and not for a forecast's read.
    let mut changed_symbols: HashMap<String, BTreeSet<(Vec<u8>, String, String)>> = HashMap::new();
    let mut symbols_truncated = false;
    // FU1 (CO6's review): each task its share, so one large task can't leave
    // every pair at none.
    let share = SYMBOL_ROWS / shared_paths.len().max(1);
    for (session, paths) in shared_paths {
        let mut symbol_rows = share;
        let changes = super::symbols::changes_in(
            &store,
            &session,
            paths,
            super::query::SYMBOL_CHANGES,
            &mut symbol_rows,
        )?;
        symbols_truncated |= changes.truncated;
        let keys = changes
            .files
            .into_iter()
            .flat_map(|(path, list)| {
                list.into_iter().map(move |(symbol, _)| {
                    (
                        path.clone(),
                        super::symbols::qualified(&symbol),
                        symbol.kind,
                    )
                })
            })
            .collect();
        changed_symbols.insert(session, keys);
    }
    let mut out_pairs = Vec::new();
    // TR1: the pairs past the cut; never shown as if nothing were shared.
    let mut unlisted: Vec<(String, String)> = Vec::new();
    for ((a, b), pair) in listed {
        if !unlisted.is_empty() {
            unlisted.push((a, b));
            continue;
        }
        let shared_symbols: Vec<&(Vec<u8>, String, String)> =
            match (changed_symbols.get(&a), changed_symbols.get(&b)) {
                (Some(x), Some(y)) => x.intersection(y).collect(),
                _ => Vec::new(),
            };
        let entry = json!({
            "a": &a,
            "b": &b,
            "live": live[&a] && live[&b],
            "paths": {
                "count": pair.count,
                "top": pair.top.iter().map(|p| lossy(p)).collect::<Vec<_>>(),
                "delete_modify": pair.delete_modify.len(),
            },
            "dependencies": {
                "count": by_pair.get(&(a.clone(), b.clone())).map_or(0, Vec::len),
                // CO4: how many of `a`'s changed files depend on `b`'s, and of `b`'s on `a`'s.
                "a_depends": by_pair.get(&(a.clone(), b.clone())).into_iter().flatten().filter(|d| d.dependent == *a).count(),
                "b_depends": by_pair.get(&(a.clone(), b.clone())).into_iter().flatten().filter(|d| d.dependent == *b).count(),
                "top": by_pair.get(&(a.clone(), b.clone())).into_iter().flatten().take(TOP_PATHS).map(|d| json!({
                    "dependent": d.dependent,
                    "file": lossy(&d.file),
                    "changed_by": d.changed_by,
                    "depends_on": lossy(&d.depends_on),
                    "via": d.via.iter().map(|p| lossy(p)).collect::<Vec<_>>(),
                })).collect::<Vec<_>>(),
            },
            // CO6: definitions both changed, in path order.
            "symbols": {
                "count": shared_symbols.len(),
                "top": shared_symbols.iter().take(TOP_PATHS).map(|(path, name, kind)| json!({
                    "path": lossy(path), "name": name, "kind": kind,
                })).collect::<Vec<_>>(),
            },
        });
        let size = serde_json::to_vec(&entry)?.len() + 1;
        if out_pairs.len() == MAX_PAIRS || bytes + size > MAX_BYTES {
            truncated = true;
            unlisted.push((a, b));
            continue;
        }
        bytes += size;
        out_pairs.push(entry);
    }
    for task in &mut tasks {
        let id = task["session"].as_str().unwrap_or_default().to_owned();
        task["pairs_unlisted"] = json!(unlisted
            .iter()
            .filter(|(a, b)| *a == id || *b == id)
            .count());
    }
    let unlisted_live: Vec<Value> = unlisted
        .iter()
        .filter(|(a, b)| live[a] && live[b])
        .map(|(a, b)| json!({"a": a, "b": b}))
        .collect();
    let revision = store.revision()?;
    snapshot.finish()?;
    Ok(
        json!({"status": "complete", "base_revision": revision, "depth": depth.clamp(1, MAX_DEPTH),
              "tasks": tasks, "pairs": out_pairs, "truncated": truncated,
              "pairs_unlisted": unlisted.len(), "unlisted_live": unlisted_live,
              "dependencies_truncated": dependencies_truncated,
              "symbols_truncated": symbols_truncated}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::codegraph::store::{OverlayRow, OverlayStatus, SessionRow};

    fn session(store: &mut Store, id: &str, live: bool, rows: &[(&str, OverlayStatus)]) {
        store
            .put_session(&SessionRow {
                session: id.into(),
                worktree: format!("/w/{id}").into_bytes(),
                head: None,
                merge_base: None,
                live,
                listed_at: None,
                tracking_limited: false,
            })
            .unwrap();
        let mut batch = store.overlay_batch(id).unwrap();
        for (path, status) in rows {
            batch
                .put(
                    &OverlayRow {
                        path: path.as_bytes().to_vec(),
                        base_digest: (*status != OverlayStatus::Added)
                            .then(|| "sha256:base".into()),
                        digest: (*status != OverlayStatus::Deleted).then(|| format!("sha256:{id}")),
                        status: *status,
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

    #[test]
    fn tasks_sharing_paths_are_pairs_and_a_deletion_another_changed_warns_both() {
        use OverlayStatus::*;
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        session(
            &mut store,
            "a",
            true,
            &[
                ("src/x.js", Modified),
                ("src/y.js", Modified),
                ("only-a.js", Added),
            ],
        );
        session(
            &mut store,
            "b",
            true,
            &[("src/x.js", Modified), ("src/y.js", Deleted)],
        );
        session(&mut store, "c", true, &[("src/z.js", Modified)]);
        session(&mut store, "d", false, &[("src/x.js", Modified)]);
        // Live tasks: a and b share two paths, one deleted by b.
        assert_eq!(counts(&store).unwrap(), (1, 2));
        let known: BTreeSet<String> = ["a", "b", "c", "d"].map(String::from).into();
        let reply = read(&project, &known, DEFAULT_DEPTH, true).unwrap();
        let pairs = reply["pairs"].as_array().unwrap();
        // a–b (2 paths), then a–d and b–d (1 each); d isn't live.
        assert_eq!(pairs.len(), 3);
        assert_eq!(
            (pairs[0]["a"].as_str(), pairs[0]["b"].as_str()),
            (Some("a"), Some("b"))
        );
        assert_eq!(pairs[0]["paths"]["count"], 2);
        assert_eq!(pairs[0]["paths"]["top"], json!(["src/x.js", "src/y.js"]));
        assert_eq!(pairs[0]["paths"]["delete_modify"], 1);
        assert_eq!(pairs[0]["live"], true);
        assert!(pairs[1..]
            .iter()
            .all(|p| p["live"] == false && p["paths"]["count"] == 1));
        let tasks = reply["tasks"].as_array().unwrap();
        let task = |id: &str| tasks.iter().find(|t| t["session"] == id).unwrap().clone();
        assert_eq!(task("a")["overlay"]["files"], 3);
        assert_eq!(task("b")["overlay"]["deleted"], 1);
        let warning = &task("b")["warnings"][0];
        assert_eq!(warning["kind"], "delete_modify");
        assert_eq!(warning["other"], "a");
        assert_eq!(warning["deleted"], 1);
        assert_eq!(warning["paths"], json!(["src/y.js"]));
        assert_eq!(task("a")["warnings"][0]["deleted"], 0);
        assert_eq!(task("b")["warnings_total"], 1);
        assert!(task("c")["warnings"].as_array().unwrap().is_empty());
        // Only the tasks the runtime has.
        let some: BTreeSet<String> = ["a", "c"].map(String::from).into();
        let reply = read(&project, &some, DEFAULT_DEPTH, true).unwrap();
        assert!(reply["pairs"].as_array().unwrap().is_empty());
        assert_eq!(reply["tasks"].as_array().unwrap().len(), 2);
    }

    #[test]
    fn a_read_stays_under_its_budget() {
        use OverlayStatus::*;
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        // 30 tasks all sharing 16 long paths: 435 pairs, past MAX_PAIRS.
        let paths: Vec<String> = (0..16)
            .map(|n| format!("{}/{n}.js", "d".repeat(900)))
            .collect();
        let known: BTreeSet<String> = (0..30).map(|n| format!("t{n:02}")).collect();
        for id in &known {
            let rows: Vec<(&str, OverlayStatus)> =
                paths.iter().map(|p| (p.as_str(), Modified)).collect();
            session(&mut store, id, true, &rows);
        }
        let reply = read(&project, &known, DEFAULT_DEPTH, true).unwrap();
        assert!(serde_json::to_vec(&reply).unwrap().len() <= MAX_BYTES);
        assert_eq!(reply["truncated"], true);
        assert!(reply["pairs"].as_array().unwrap().len() <= MAX_PAIRS);
        assert_eq!(counts(&store).unwrap(), (435, 0));
    }

    #[test]
    fn pairs_past_the_cut_are_counted_running_ones_first_and_named() {
        // TR1: 25 ended tasks and 6 running ones all share 16 long paths:
        // 465 pairs, past MAX_PAIRS and the byte budget.
        use OverlayStatus::*;
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        let paths: Vec<String> = (0..16)
            .map(|n| format!("{}/{n}.js", "d".repeat(900)))
            .collect();
        let known: BTreeSet<String> = (0..31).map(|n| format!("t{n:02}")).collect();
        for (n, id) in known.iter().enumerate() {
            let rows: Vec<(&str, OverlayStatus)> =
                paths.iter().map(|p| (p.as_str(), Modified)).collect();
            // The running ones sort last by id: only liveness puts them first.
            session(&mut store, id, n >= 25, &rows);
        }
        let reply = read(&project, &known, DEFAULT_DEPTH, false).unwrap();
        assert!(serde_json::to_vec(&reply).unwrap().len() <= MAX_BYTES);
        let pairs = reply["pairs"].as_array().unwrap();
        let unlisted = reply["pairs_unlisted"].as_u64().unwrap() as usize;
        assert_eq!(reply["truncated"], true);
        assert_eq!(pairs.len() + unlisted, 465, "every pair listed or counted");
        // The 15 pairs of running tasks come first.
        assert!(
            pairs[..15].iter().all(|p| p["live"] == true),
            "{:?}",
            &pairs[..15]
        );
        assert_eq!(reply["unlisted_live"], json!([]), "none of them cut");
        assert!(pairs[15..].iter().all(|p| p["live"] == false));
        // Each task says how many of its pairs aren't listed.
        let per_task: usize = reply["tasks"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| t["pairs_unlisted"].as_u64().unwrap() as usize)
            .sum();
        assert_eq!(per_task, 2 * unlisted);
    }

    #[test]
    fn running_pairs_past_the_byte_budget_are_named_for_the_forecasts() {
        // 20 running tasks sharing 16 long paths: 190 pairs of about 15 KB.
        use OverlayStatus::*;
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        let paths: Vec<String> = (0..16)
            .map(|n| format!("{}/{n}.js", "d".repeat(900)))
            .collect();
        let known: BTreeSet<String> = (0..20).map(|n| format!("t{n:02}")).collect();
        for id in &known {
            let rows: Vec<(&str, OverlayStatus)> =
                paths.iter().map(|p| (p.as_str(), Modified)).collect();
            session(&mut store, id, true, &rows);
        }
        let reply = read(&project, &known, DEFAULT_DEPTH, false).unwrap();
        assert!(serde_json::to_vec(&reply).unwrap().len() <= MAX_BYTES);
        let listed = reply["pairs"].as_array().unwrap().len();
        let named = reply["unlisted_live"].as_array().unwrap();
        assert!(listed > 0 && !named.is_empty(), "{listed} listed");
        assert_eq!(listed + named.len(), 190);
        assert_eq!(
            reply["pairs_unlisted"].as_u64().unwrap() as usize,
            named.len()
        );
        let mut all: BTreeSet<(String, String)> = reply["pairs"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| {
                (
                    p["a"].as_str().unwrap().into(),
                    p["b"].as_str().unwrap().into(),
                )
            })
            .collect();
        all.extend(named.iter().map(|p| {
            (
                p["a"].as_str().unwrap().into(),
                p["b"].as_str().unwrap().into(),
            )
        }));
        assert_eq!(all.len(), 190, "each pair once");
    }

    #[test]
    fn warnings_of_many_tasks_stay_within_their_share_and_leave_the_pairs_room() {
        // CO1 review: 30 tasks sharing 16 long paths, even ones deleting what
        // odd ones change: 225 delete/modify pairs, up to 15 warnings a task.
        use OverlayStatus::*;
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        let paths: Vec<String> = (0..16)
            .map(|n| format!("{}/{n}.js", "d".repeat(900)))
            .collect();
        let known: BTreeSet<String> = (0..30).map(|n| format!("t{n:02}")).collect();
        for (n, id) in known.iter().enumerate() {
            let status = if n % 2 == 0 { Deleted } else { Modified };
            let rows: Vec<(&str, OverlayStatus)> =
                paths.iter().map(|p| (p.as_str(), status)).collect();
            session(&mut store, id, true, &rows);
        }
        let reply = read(&project, &known, DEFAULT_DEPTH, true).unwrap();
        let size = serde_json::to_vec(&reply).unwrap().len();
        assert!(size <= MAX_BYTES, "{size} bytes");
        assert_eq!(reply["truncated"], true);
        assert!(
            !reply["pairs"].as_array().unwrap().is_empty(),
            "the pairs keep room"
        );
        let tasks = reply["tasks"].as_array().unwrap();
        assert_eq!(tasks.len(), 30);
        assert!(tasks
            .iter()
            .all(|t| t["warnings"].as_array().unwrap().len() <= MAX_WARNINGS));
        assert!(tasks.iter().all(|t| t["warnings_total"] == 15));
        assert_eq!(counts(&store).unwrap(), (435, 450));
    }

    /// CO2: a base where `c.ts` imports `b.ts` imports `a.ts`, and three tasks
    /// changing one each (B's and C's with their own edges).
    fn chain() -> (tempfile::TempDir, std::path::PathBuf, Store) {
        use crate::codegraph::store::{
            BaseMeta, Confidence, Edge, EdgeKind, FileRow, FileStatus, Status, Target,
        };
        use OverlayStatus::*;
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        let edge = |target: &str| Edge {
            target: Target::Path(target.as_bytes().to_vec()),
            kind: EdgeKind::Imports,
            count: 1,
            confidence: Confidence::Exact,
            resolver: "test".into(),
            reason: None,
            line: Some(1),
        };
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
        for (path, imports) in [
            ("a.ts", vec![]),
            ("b.ts", vec![edge("a.ts")]),
            ("c.ts", vec![edge("b.ts")]),
        ] {
            batch
                .put_file(
                    &FileRow {
                        path: path.as_bytes().to_vec(),
                        owner: None,
                        language: None,
                        size: 1,
                        lines: None,
                        digest: format!("sha256:{path}"),
                        flags: 0,
                        status: FileStatus::Extracted,
                        stamp: None,
                    },
                    &imports,
                )
                .unwrap();
        }
        batch.commit().unwrap();
        store.finish_base(Status::Complete, &[]).unwrap();
        session(&mut store, "a", true, &[("a.ts", Modified)]);
        session(&mut store, "b", true, &[("b.ts", Modified)]);
        session(&mut store, "c", true, &[("c.ts", Modified)]);
        // B's and C's changed files keep their imports (as LM5b stores them).
        for (id, path, target) in [("b", "b.ts", "a.ts"), ("c", "c.ts", "b.ts")] {
            let mut batch = store.overlay_batch(id).unwrap();
            batch.set_edges(path.as_bytes(), &[edge(target)]).unwrap();
            batch.commit().unwrap();
        }
        (temp, project, store)
    }

    #[test]
    fn a_changed_file_depending_on_another_task_s_change_is_a_dependency_with_its_chain() {
        let (_temp, project, store) = chain();
        let ids: Vec<String> = ["a", "b", "c"].map(String::from).to_vec();
        let (found, cut) = dependencies(&store, &ids, 1).unwrap();
        assert!(!cut);
        let short = |d: &Dependency| {
            (
                d.dependent.clone(),
                String::from_utf8(d.file.clone()).unwrap(),
                d.changed_by.clone(),
                d.via
                    .iter()
                    .map(|p| String::from_utf8(p.clone()).unwrap())
                    .collect::<Vec<_>>(),
            )
        };
        let mut one: Vec<_> = found.iter().map(short).collect();
        one.sort();
        // At depth 1: B's b.ts imports A's a.ts; C's c.ts imports B's b.ts.
        assert_eq!(
            one,
            [
                (
                    "b".into(),
                    "b.ts".into(),
                    "a".into(),
                    vec!["b.ts".to_owned(), "a.ts".to_owned()]
                ),
                (
                    "c".into(),
                    "c.ts".into(),
                    "b".into(),
                    vec!["c.ts".to_owned(), "b.ts".to_owned()]
                ),
            ]
        );
        // At depth 2 also C's c.ts on A's a.ts, through the base's b.ts.
        let (found, _) = dependencies(&store, &ids, 2).unwrap();
        let two: Vec<_> = found.iter().map(short).collect();
        assert!(two.contains(&(
            "c".into(),
            "c.ts".into(),
            "a".into(),
            vec!["c.ts".to_owned(), "b.ts".to_owned(), "a.ts".to_owned()]
        )));
        // The read: A and C share no path, only that dependency, and are a pair.
        let known: BTreeSet<String> = ["a", "b", "c"].map(String::from).into();
        let reply = read(&project, &known, 2, true).unwrap();
        let pairs = reply["pairs"].as_array().unwrap();
        let ac = pairs
            .iter()
            .find(|p| p["a"] == "a" && p["b"] == "c")
            .unwrap();
        assert_eq!(ac["paths"]["count"], 0);
        assert_eq!(ac["dependencies"]["count"], 1);
        assert_eq!(
            (
                ac["dependencies"]["a_depends"].as_u64(),
                ac["dependencies"]["b_depends"].as_u64()
            ),
            (Some(0), Some(1))
        );
        assert_eq!(
            ac["dependencies"]["top"][0]["via"],
            json!(["c.ts", "b.ts", "a.ts"])
        );
        assert_eq!(ac["dependencies"]["top"][0]["dependent"], "c");
        assert_eq!(reply["depth"], 2);
        assert_eq!(reply["dependencies_truncated"], false);
        // Depth 1: no A–C pair.
        let reply = read(&project, &known, 1, true).unwrap();
        assert!(!reply["pairs"]
            .as_array()
            .unwrap()
            .iter()
            .any(|p| p["a"] == "a" && p["b"] == "c"));
    }

    #[test]
    fn a_file_the_dependent_task_deleted_is_no_dependency() {
        use OverlayStatus::*;
        let (_temp, _project, mut store) = chain();
        // B deletes b.ts instead: nothing of B's depends on anything.
        let mut batch = store.overlay_batch("b").unwrap();
        batch.remove(b"b.ts").unwrap();
        batch.commit().unwrap();
        session(&mut store, "b", true, &[("b.ts", Deleted)]);
        let ids: Vec<String> = ["a", "b"].map(String::from).to_vec();
        let (found, _) = dependencies(&store, &ids, 3).unwrap();
        assert!(found.iter().all(|d| d.dependent != "b"), "{found:?}");
    }

    #[test]
    fn a_file_the_dependent_deleted_is_no_part_of_its_chains() {
        // D added x.ts importing b.ts, which D deleted (and B changed).
        use crate::codegraph::store::{Confidence, Edge, EdgeKind, Target};
        use OverlayStatus::*;
        let (_temp, _project, mut store) = chain();
        session(&mut store, "d", true, &[("x.ts", Added), ("b.ts", Deleted)]);
        let mut batch = store.overlay_batch("d").unwrap();
        let edge = Edge {
            target: Target::Path(b"b.ts".to_vec()),
            kind: EdgeKind::Imports,
            count: 1,
            confidence: Confidence::Exact,
            resolver: "test".into(),
            reason: None,
            line: Some(1),
        };
        batch.set_edges(b"x.ts", &[edge]).unwrap();
        batch.commit().unwrap();
        let ids: Vec<String> = ["a", "b", "c", "d"].map(String::from).to_vec();
        let (found, _) = dependencies(&store, &ids, 3).unwrap();
        assert!(found.iter().all(|d| d.dependent != "d"), "{found:?}");
    }

    #[test]
    fn a_cut_loses_only_the_deepest_level() {
        // Level 1 looks at two edges (b.ts → a.ts, c.ts → b.ts), level 2 at one
        // (C's walk through the base's b.ts → a.ts).
        let (_temp, _project, store) = chain();
        let ids: Vec<String> = ["a", "b", "c"].map(String::from).to_vec();
        let shallow: BTreeSet<_> = dependencies(&store, &ids, 1)
            .unwrap()
            .0
            .iter()
            .map(key)
            .collect();
        let (found, cut) = dependencies_within(&store, &ids, 3, 2).unwrap();
        assert!(cut);
        assert_eq!(found.iter().map(key).collect::<BTreeSet<_>>(), shallow);
        let (found, cut) = dependencies_within(&store, &ids, 3, 3).unwrap();
        assert!(!cut && found.len() == shallow.len() + 1, "{found:?}");
    }

    #[test]
    fn a_file_the_dependent_changed_too_is_a_shared_path_not_a_dependency() {
        // B changes a.ts too: its b.ts imports its own a.ts, not A's; C's chain
        // still goes through B's b.ts.
        use OverlayStatus::*;
        let (_temp, _project, mut store) = chain();
        session(&mut store, "b", true, &[("a.ts", Modified)]);
        let ids: Vec<String> = ["a", "b", "c"].map(String::from).to_vec();
        let (found, _) = dependencies(&store, &ids, 2).unwrap();
        assert!(found.iter().all(|d| d.dependent != "b"), "{found:?}");
        assert!(
            found
                .iter()
                .any(|d| d.dependent == "c" && d.changed_by == "a"),
            "{found:?}"
        );
    }

    fn key(d: &Dependency) -> (String, Vec<u8>, String, Vec<u8>) {
        (
            d.dependent.clone(),
            d.file.clone(),
            d.changed_by.clone(),
            d.depends_on.clone(),
        )
    }

    #[test]
    fn a_deeper_walk_finds_everything_a_shallower_one_does() {
        // CO2 review: depth 1's dependencies are among depth 2's and 3's.
        let (_temp, _project, store) = chain();
        let ids: Vec<String> = ["a", "b", "c"].map(String::from).to_vec();
        let mut previous: BTreeSet<_> = BTreeSet::new();
        for depth in 1..=MAX_DEPTH {
            let (found, cut) = dependencies(&store, &ids, depth).unwrap();
            assert!(!cut);
            let now: BTreeSet<_> = found.iter().map(key).collect();
            assert!(previous.is_subset(&now), "depth {depth}");
            previous = now;
        }
    }

    #[test]
    fn a_changed_file_s_own_imports_replace_the_base_s() {
        // B's b.ts no longer imports a.ts (the base's) but c.ts.
        use crate::codegraph::store::{Confidence, Edge, EdgeKind, Target};
        let (_temp, _project, mut store) = chain();
        let mut batch = store.overlay_batch("b").unwrap();
        let edge = Edge {
            target: Target::Path(b"c.ts".to_vec()),
            kind: EdgeKind::Imports,
            count: 1,
            confidence: Confidence::Exact,
            resolver: "test".into(),
            reason: None,
            line: Some(1),
        };
        batch.set_edges(b"b.ts", &[edge]).unwrap();
        batch.commit().unwrap();
        let ids: Vec<String> = ["a", "b", "c"].map(String::from).to_vec();
        let (found, _) = dependencies(&store, &ids, 1).unwrap();
        let mine: Vec<_> = found
            .iter()
            .filter(|d| d.dependent == "b")
            .map(|d| (d.changed_by.as_str(), d.depends_on.as_slice()))
            .collect();
        assert_eq!(mine, [("c", b"c.ts".as_slice())]);
    }

    #[test]
    fn a_hub_with_thousands_of_importers_costs_no_walk_its_budget() {
        // A changed hub.ts, which 5,000 base files import; C changed z.ts,
        // which B's x.ts reaches through y.ts.
        use crate::codegraph::store::{
            BaseMeta, Confidence, Edge, EdgeKind, FileRow, FileStatus, Status, Target,
        };
        use OverlayStatus::*;
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        let edge = |target: &str| Edge {
            target: Target::Path(target.as_bytes().to_vec()),
            kind: EdgeKind::Imports,
            count: 1,
            confidence: Confidence::Exact,
            resolver: "test".into(),
            reason: None,
            line: Some(1),
        };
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
        let mut files: Vec<(String, Vec<Edge>)> = (0..5000)
            .map(|n| (format!("lib/m{n:04}.ts"), vec![edge("hub.ts")]))
            .collect();
        files.push(("hub.ts".into(), vec![]));
        files.push(("x.ts".into(), vec![edge("y.ts")]));
        files.push(("y.ts".into(), vec![edge("z.ts")]));
        files.push(("z.ts".into(), vec![]));
        files.sort_by(|a, b| a.0.cmp(&b.0));
        let mut batch = store.base_batch().unwrap();
        for (path, imports) in &files {
            batch
                .put_file(
                    &FileRow {
                        path: path.as_bytes().to_vec(),
                        owner: None,
                        language: None,
                        size: 1,
                        lines: None,
                        digest: format!("sha256:{path}"),
                        flags: 0,
                        status: FileStatus::Extracted,
                        stamp: None,
                    },
                    imports,
                )
                .unwrap();
        }
        batch.commit().unwrap();
        store.finish_base(Status::Complete, &[]).unwrap();
        session(&mut store, "a", true, &[("hub.ts", Modified)]);
        session(&mut store, "b", true, &[("x.ts", Modified)]);
        session(&mut store, "c", true, &[("z.ts", Modified)]);
        let mut batch = store.overlay_batch("b").unwrap();
        batch.set_edges(b"x.ts", &[edge("y.ts")]).unwrap();
        batch.commit().unwrap();
        let ids: Vec<String> = ["a", "b", "c"].map(String::from).to_vec();
        let (found, cut) = dependencies(&store, &ids, 2).unwrap();
        assert!(!cut);
        assert_eq!(
            found
                .iter()
                .map(|d| (d.dependent.as_str(), d.changed_by.as_str(), d.via.len()))
                .collect::<Vec<_>>(),
            [("b", "c", 3)]
        );
    }

    #[test]
    #[ignore]
    fn bench_counts_with_ended_tasks() {
        // CO1 review: 18 ended tasks sharing 10,000 paths with 2 live ones.
        use OverlayStatus::*;
        let temp = tempfile::tempdir().unwrap();
        let project = temp.path().join("project");
        std::fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        let paths: Vec<String> = (0..10_000).map(|n| format!("src/f{n:05}.ts")).collect();
        let rows: Vec<(&str, OverlayStatus)> =
            paths.iter().map(|p| (p.as_str(), Modified)).collect();
        let tasks: usize = std::env::var("BENCH_TASKS")
            .ok()
            .and_then(|v| v.parse().ok())
            .unwrap_or(20);
        for k in 0..tasks {
            session(&mut store, &format!("t{k:02}"), k < 2, &rows);
        }
        let plan: Vec<String> = store
            .conn
            .prepare(&format!("EXPLAIN QUERY PLAN {}", COUNTS))
            .unwrap()
            .query_map([], |r| r.get::<_, String>(3))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        eprintln!("plan: {plan:?}");
        let started = std::time::Instant::now();
        for _ in 0..5 {
            assert_eq!(counts(&store).unwrap(), (1, 0));
        }
        eprintln!("counts: {:?} a call", started.elapsed() / 5);
    }
}
