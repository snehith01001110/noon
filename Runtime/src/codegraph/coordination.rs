//! CO1: where tasks' changes meet, from their overlays in the code graph.
//!
//! - **Path overlap:** the same path changed by two tasks (in their overlays:
//!   added, modified or deleted against the base). Not a merge verdict: two
//!   tasks can change one file without conflicting, and a forecast (CO3) says
//!   more.
//! - **`delete_modify`:** a path one task deleted and another added or
//!   modified, a warning for both.
//!
//! The indexer child counts what live tasks share after each delta that
//! changes an overlay ([`counts`]), for `activity.read`'s `coordination`;
//! `project.coordination.read` reads it in full ([`read`]) on the inspection
//! lane. Both compare overlays, so tasks are compared as changed against the
//! same base: the project checkout's files as of its newest full map (its
//! working tree, not its HEAD).

use super::store::Store;
use anyhow::Result;
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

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
pub fn counts(store: &Store) -> Result<(usize, usize)> {
    let mut statement = store.conn.prepare_cached(
        "SELECT coalesce(sum((a.status = 'deleted') != (b.status = 'deleted')), 0)
         FROM overlays a
         JOIN overlays b ON b.path = a.path AND b.session > a.session
         JOIN overlay_sessions sa ON sa.session = a.session AND sa.live = 1
         JOIN overlay_sessions sb ON sb.session = b.session AND sb.live = 1
         GROUP BY a.session, b.session",
    )?;
    let (mut pairs, mut warned) = (0, 0);
    for delete_modify in statement.query_map([], |r| r.get::<_, i64>(0))? {
        pairs += 1;
        if delete_modify? > 0 {
            warned += 1;
        }
    }
    Ok((pairs, warned * 2))
}

fn lossy(path: &[u8]) -> String {
    String::from_utf8_lossy(path).into_owned()
}

/// `project.coordination.read`: the tasks the runtime has (`known`), each with
/// its overlay's counts and warnings, and every pair of them that shares a
/// path. `{"status": "none"}` while the project has no code graph.
pub fn read(project_dir: &Path, known: &BTreeSet<String>) -> Result<Value> {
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
    let mut listed = pairs(shared(&store, Some(&known.clone()))?)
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
    // The most shared paths first, then by the tasks' order.
    listed.sort_by(|x, y| y.1.count.cmp(&x.1.count).then_with(|| x.0.cmp(&y.0)));
    let mut bytes = 1024usize;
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
    let mut out_pairs = Vec::new();
    for ((a, b), pair) in listed {
        let entry = json!({
            "a": a,
            "b": b,
            "live": live[&a] && live[&b],
            "paths": {
                "count": pair.count,
                "top": pair.top.iter().map(|p| lossy(p)).collect::<Vec<_>>(),
                "delete_modify": pair.delete_modify.len(),
            },
        });
        let size = serde_json::to_vec(&entry)?.len() + 1;
        if out_pairs.len() == MAX_PAIRS || bytes + size > MAX_BYTES {
            truncated = true;
            break;
        }
        bytes += size;
        out_pairs.push(entry);
    }
    let revision = store.revision()?;
    snapshot.finish()?;
    Ok(
        json!({"status": "complete", "base_revision": revision, "tasks": tasks,
              "pairs": out_pairs, "truncated": truncated}),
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
        let reply = read(&project, &known).unwrap();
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
        let reply = read(&project, &some).unwrap();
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
        let reply = read(&project, &known).unwrap();
        assert!(serde_json::to_vec(&reply).unwrap().len() <= MAX_BYTES);
        assert_eq!(reply["truncated"], true);
        assert!(reply["pairs"].as_array().unwrap().len() <= MAX_PAIRS);
        assert_eq!(counts(&store).unwrap(), (435, 0));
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
        let reply = read(&project, &known).unwrap();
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
}
