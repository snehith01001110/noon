//! Each task's last touched file (AG-R2): where its agent stands on the map.
//!
//! The app placed agents from the activity records it retains (512 of the
//! journal's 4,096), so a continuous writer pushed a quiet agent's last touch
//! out in about 30 s and its token moved to the project's edge. This keeps
//! each task's newest touch beside the journal, in the same transaction as the
//! record, and the snapshot sends it (`last_touches`).
//!
//! The rule is the app's (`ArchitectureOverlaySession.observedFiles`): a read,
//! search or edit naming a file; a watcher write of a file the hooks reported
//! edited at most `HOOK_ECHO_MS` before is that edit seen again and skipped;
//! the newest by time, then journal order. It is derived data: an unreadable
//! value is started again, never an error that stops the runtime.
//!
//! Stored in `metadata` (`last_touch:<session>`), so the schema is unchanged
//! and an older runtime keeps opening the database. Records it appended in the
//! meantime are applied when this runtime opens it again (`catch_up`): each
//! task's state remembers the newest record applied, so replays are idempotent.
use crate::activity::Observation;
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

const PREFIX: &str = "last_touch:";
/// The first key after every `last_touch:` key (`;` follows `:`), so a range
/// on the metadata key's index finds them all.
const PREFIX_END: &str = "last_touch;";
/// How long after a hook edit the watcher's write of the same file is that
/// edit seen again (ms): the app's `ArchitectureOverlaySession.hookEchoWindow`.
pub const HOOK_ECHO_MS: i64 = 2_000;
/// Hook edits remembered for the echo rule, at most: those older than
/// `HOOK_ECHO_MS` before the newest record are dropped, and a task edits far
/// fewer files in 2 s through its hooks (each is a tool call).
const HOOK_EDITS: usize = 64;

/// A task's newest touch, as the snapshot sends it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Touch {
    pub file_id: String,
    /// `read`, `search` or `edit`.
    pub kind: String,
    /// When (Unix ms), as the record says.
    pub at: i64,
    /// The record's journal position.
    pub seq: i64,
    /// XP4: where the file is when it isn't in the task's workspace (an
    /// `outside` record): `file_id` is then relative to that checkout.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub place: Option<crate::place::PlaceRef>,
}

impl Touch {
    /// The app's `ArchitectureTouch.isNewer`: by time, then journal order.
    fn is_newer(&self, other: &Touch) -> bool {
        (self.at, self.seq) > (other.at, other.seq)
    }
}

#[derive(Debug, Default, Clone, PartialEq, Serialize, Deserialize)]
struct State {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    touch: Option<Touch>,
    /// The newest journal record applied.
    #[serde(default)]
    through: i64,
    /// Each file the hooks reported edited lately and when, oldest first.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    hook_edits: Vec<(String, i64)>,
}

impl State {
    /// Applies one journal record; false when it changes nothing stored.
    fn apply(&mut self, seq: i64, event: &Observation) -> bool {
        let Some(file) = event.file_id.as_deref() else {
            return false;
        };
        // XP4: an `outside` record with a file is a touch of kind `value`, in its place.
        let outside = event.kind == crate::outside::KIND;
        if !(matches!(event.kind.as_str(), "read" | "search" | "edit")
            || outside && event.place.is_some())
            || seq <= self.through
        {
            return false;
        }
        self.through = seq;
        // An older hook edit can't make this record, or a later one, an echo.
        self.hook_edits
            .retain(|(_, at)| event.at.saturating_sub(*at) <= HOOK_ECHO_MS);
        // The echo rule is for the task's own workspace only.
        if event.kind == "edit" && !outside {
            if event.source == crate::workspace_watch::SOURCE {
                let echo = self
                    .hook_edits
                    .iter()
                    .any(|(edited, at)| edited == file && event.at - at <= HOOK_ECHO_MS);
                if echo {
                    return true;
                }
            } else {
                self.hook_edits.retain(|(edited, _)| edited != file);
                self.hook_edits.push((file.to_owned(), event.at));
                if self.hook_edits.len() > HOOK_EDITS {
                    self.hook_edits.remove(0);
                }
            }
        }
        let touch = Touch {
            file_id: file.to_owned(),
            kind: if outside {
                event.value.clone()
            } else {
                event.kind.clone()
            },
            at: event.at,
            seq,
            place: if outside { event.place.clone() } else { None },
        };
        if self
            .touch
            .as_ref()
            .is_none_or(|current| touch.is_newer(current))
        {
            self.touch = Some(touch);
        }
        true
    }
}

fn key(session: &str) -> String {
    format!("{PREFIX}{session}")
}

fn load(conn: &Connection, session: &str) -> Result<State> {
    let value: Option<String> = conn
        .query_row(
            "SELECT value FROM metadata WHERE key=?1",
            [key(session)],
            |r| r.get(0),
        )
        .optional()?;
    // Derived data: an unreadable value starts again.
    Ok(value
        .and_then(|value| serde_json::from_str(&value).ok())
        .unwrap_or_default())
}

fn save(conn: &Connection, session: &str, state: &State) -> Result<()> {
    conn.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        params![key(session), serde_json::to_string(state)?],
    )?;
    Ok(())
}

/// Applies a record just appended at `seq`, in the caller's transaction.
pub fn observe(conn: &Connection, seq: i64, event: &Observation) -> Result<()> {
    if event.file_id.is_none() {
        return Ok(());
    }
    let mut state = load(conn, &event.session_id)?;
    if state.apply(seq, event) {
        save(conn, &event.session_id, &state)?;
    }
    Ok(())
}

/// At open: applies the retained records an older runtime appended without
/// keeping last touches, and forgets the touches of tasks it deleted.
pub fn catch_up(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    tx.execute(
        "DELETE FROM metadata WHERE key>=?1 AND key<?2 AND substr(key,?3) NOT IN (SELECT id FROM sessions)",
        params![PREFIX, PREFIX_END, PREFIX.len() as i64 + 1],
    )?;
    let mut states = HashMap::<String, State>::new();
    let mut changed = std::collections::HashSet::<String>::new();
    {
        let mut stmt = tx.prepare("SELECT seq,data FROM activity ORDER BY seq")?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            // The journal's reader reports a malformed record; here it is skipped.
            let (Ok(seq), Ok(data)) = (row.get::<_, i64>(0), row.get::<_, String>(1)) else {
                continue;
            };
            let Ok(event) = serde_json::from_str::<Observation>(&data) else {
                continue;
            };
            if event.file_id.is_none() {
                continue;
            }
            if !states.contains_key(&event.session_id) {
                states.insert(event.session_id.clone(), load(&tx, &event.session_id)?);
            }
            if states
                .get_mut(&event.session_id)
                .unwrap()
                .apply(seq, &event)
            {
                changed.insert(event.session_id.clone());
            }
        }
    }
    for session in changed {
        save(&tx, &session, &states[&session])?;
    }
    tx.commit()?;
    Ok(())
}

/// Every task's last touch in its own project's paths (XP4: none in another
/// project; the agents' facts compare and print paths of one project).
pub fn all_here(conn: &Connection) -> Result<HashMap<String, Touch>> {
    Ok(all(conn)?
        .into_iter()
        .filter(|(_, t)| t.place.is_none())
        .collect())
}

/// Every task's last touch, by session.
pub fn all(conn: &Connection) -> Result<HashMap<String, Touch>> {
    let mut stmt = conn.prepare("SELECT key,value FROM metadata WHERE key>=?1 AND key<?2")?;
    let rows = stmt.query_map(params![PREFIX, PREFIX_END], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
    })?;
    let mut touches = HashMap::new();
    for row in rows {
        let (key, value) = row?;
        let touch = serde_json::from_str::<State>(&value)
            .ok()
            .and_then(|state| state.touch);
        if let (Some(session), Some(touch)) = (key.strip_prefix(PREFIX), touch) {
            touches.insert(session.to_owned(), touch);
        }
    }
    Ok(touches)
}

/// Forgets a deleted task's last touch, in the caller's transaction.
pub fn forget(conn: &Connection, session: &str) -> Result<()> {
    conn.execute("DELETE FROM metadata WHERE key=?1", [key(session)])?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::database::{Database, Session};
    use base64::Engine;
    use serde_json::{json, Value};

    fn id(path: &str) -> String {
        base64::engine::general_purpose::STANDARD.encode(path)
    }
    fn open(dir: &std::path::Path) -> Database {
        Database::open(&dir.join("state.sqlite3")).unwrap()
    }
    fn fixture() -> (tempfile::TempDir, Database) {
        let dir = tempfile::tempdir().unwrap();
        let db = open(dir.path());
        db.0.execute(
            "INSERT INTO projects VALUES('p','fixture','/fixture','/fixture/.git')",
            [],
        )
        .unwrap();
        for (session, integration) in [("quiet", "claude_hooks"), ("busy", "codex_terminal")] {
            let record: Session = serde_json::from_value(json!({"id":session,"project_id":"p","title":"fixture","provider":"Claude Code","program":"/bin/sh","args":[],"workspace":format!("/fixture/{session}"),"branch":format!("atlas/{session}"),"state":"preparing","created_at":1,"attention":false,"integration":integration,"agent_state":"connecting"})).unwrap();
            db.save_session(&record).unwrap();
        }
        (dir, db)
    }
    fn event(session: &str, source: &str, kind: &str, path: &str, at: i64) -> Observation {
        Observation {
            session_id: session.into(),
            project_id: "p".into(),
            at,
            source: source.into(),
            kind: kind.into(),
            value: if source == "workspace_watch" {
                "write"
            } else {
                "Read"
            }
            .into(),
            file_id: Some(id(path)),
            actor_id: None,
            call_id: None,
            text: None,
            place: None,
        }
    }
    fn append(db: &Database, events: &[Observation]) {
        let tx = db.0.unchecked_transaction().unwrap();
        for event in events {
            crate::activity::append(&tx, event).unwrap();
        }
        tx.commit().unwrap();
    }
    fn last(db: &Database, session: &str) -> Option<(String, String, i64)> {
        let snapshot = db.snapshot().unwrap();
        let touch: &Value = &snapshot["last_touches"][session];
        touch.as_object().map(|_| {
            let raw = base64::engine::general_purpose::STANDARD
                .decode(touch["file_id"].as_str().unwrap())
                .unwrap();
            (
                String::from_utf8(raw).unwrap(),
                touch["kind"].as_str().unwrap().to_owned(),
                touch["at"].as_i64().unwrap(),
            )
        })
    }

    #[test]
    fn a_quiet_tasks_last_touch_outlives_a_flood_of_another_tasks_records() {
        let (_dir, db) = fixture();
        append(
            &db,
            &[event("quiet", "claude_hooks", "read", "src/quiet.rs", 10)],
        );
        let flood: Vec<_> = (0..5_000)
            .map(|n| {
                event(
                    "busy",
                    "workspace_watch",
                    "edit",
                    &format!("gen/{n}.txt"),
                    20 + n,
                )
            })
            .collect();
        for chunk in flood.chunks(500) {
            append(&db, chunk);
        }
        let quiet_records: i64 =
            db.0.query_row(
                "SELECT count(*) FROM activity WHERE session_id='quiet'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(quiet_records, 0, "the journal turned over");
        assert_eq!(
            last(&db, "quiet"),
            Some(("src/quiet.rs".into(), "read".into(), 10))
        );
        assert_eq!(
            last(&db, "busy"),
            Some(("gen/4999.txt".into(), "edit".into(), 5_019))
        );
    }

    #[test]
    fn a_watcher_write_echoing_a_hook_edit_is_skipped_as_the_app_skips_it() {
        let (_dir, db) = fixture();
        append(
            &db,
            &[
                event("quiet", "claude_hooks", "edit", "a.swift", 1_000),
                event("quiet", "claude_hooks", "read", "b.swift", 1_100),
                // The same edit seen again by the watcher, 300 ms later.
                event("quiet", "workspace_watch", "edit", "a.swift", 1_300),
            ],
        );
        assert_eq!(
            last(&db, "quiet"),
            Some(("b.swift".into(), "read".into(), 1_100))
        );
        // A write of another file, or of the same one past the window, moves it.
        append(
            &db,
            &[event("quiet", "workspace_watch", "edit", "c.swift", 1_400)],
        );
        assert_eq!(
            last(&db, "quiet"),
            Some(("c.swift".into(), "edit".into(), 1_400))
        );
        append(
            &db,
            &[event("quiet", "workspace_watch", "edit", "a.swift", 3_001)],
        );
        assert_eq!(
            last(&db, "quiet"),
            Some(("a.swift".into(), "edit".into(), 3_001))
        );
        // A search counts; records naming no file, or another kind, don't.
        append(
            &db,
            &[event("quiet", "claude_hooks", "search", "d.swift", 3_100)],
        );
        let mut state = event("quiet", "git_status", "file_state", "e.swift", 3_200);
        state.value = "??".into();
        append(&db, &[state]);
        assert_eq!(
            last(&db, "quiet"),
            Some(("d.swift".into(), "search".into(), 3_100))
        );
    }

    #[test]
    fn the_newest_is_by_time_then_journal_order() {
        let (_dir, db) = fixture();
        append(
            &db,
            &[
                event("quiet", "claude_hooks", "read", "late.swift", 5_000),
                // Appended after, but stamped earlier (a clock step back).
                event("quiet", "claude_hooks", "read", "early.swift", 4_000),
                event("quiet", "claude_hooks", "read", "same.swift", 5_000),
            ],
        );
        assert_eq!(
            last(&db, "quiet"),
            Some(("same.swift".into(), "read".into(), 5_000))
        );
    }

    #[test]
    fn opening_applies_what_an_older_runtime_appended_once_and_recovers_bad_values() {
        let (dir, db) = fixture();
        append(
            &db,
            &[event("quiet", "claude_hooks", "read", "first.swift", 10)],
        );
        // An older runtime appends without keeping last touches.
        let older =
            serde_json::to_string(&event("quiet", "claude_hooks", "read", "older.swift", 20))
                .unwrap();
        db.0.execute(
            "INSERT INTO activity(session_id,data,bytes) VALUES('quiet',?1,?2)",
            params![older, older.len() as i64],
        )
        .unwrap();
        db.0.execute(
            "INSERT INTO metadata(key,value) VALUES('last_touch:gone','{}')",
            [],
        )
        .unwrap();
        db.0.execute(
            "INSERT INTO metadata(key,value) VALUES('last_touch:busy','not json')",
            [],
        )
        .unwrap();
        drop(db);
        let db = open(dir.path());
        assert_eq!(
            last(&db, "quiet"),
            Some(("older.swift".into(), "read".into(), 20))
        );
        let gone: i64 =
            db.0.query_row(
                "SELECT count(*) FROM metadata WHERE key='last_touch:gone'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(gone, 0, "a deleted task's touch is forgotten");
        assert_eq!(last(&db, "busy"), None, "an unreadable value starts again");
        let stored = |db: &Database| -> String {
            db.0.query_row(
                "SELECT value FROM metadata WHERE key='last_touch:quiet'",
                [],
                |r| r.get(0),
            )
            .unwrap()
        };
        let before = stored(&db);
        drop(db);
        let db = open(dir.path());
        assert_eq!(stored(&db), before, "a second open changes nothing");
        append(
            &db,
            &[event("quiet", "claude_hooks", "read", "after.swift", 30)],
        );
        assert_eq!(
            last(&db, "quiet"),
            Some(("after.swift".into(), "read".into(), 30))
        );
    }

    #[test]
    fn old_hook_edits_are_forgotten_and_a_corrupt_record_never_stops_opening() {
        let (dir, db) = fixture();
        let edits: Vec<_> = (0..40)
            .map(|n| {
                event(
                    "quiet",
                    "claude_hooks",
                    "edit",
                    &format!("e{n}.swift"),
                    1_000 + n,
                )
            })
            .collect();
        append(&db, &edits);
        append(
            &db,
            &[event("quiet", "claude_hooks", "read", "late.swift", 10_000)],
        );
        let stored: String =
            db.0.query_row(
                "SELECT value FROM metadata WHERE key='last_touch:quiet'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        let state: State = serde_json::from_str(&stored).unwrap();
        assert!(
            state.hook_edits.is_empty(),
            "edits 9 s old can't make an echo"
        );
        // A record SQLite can't read as text is skipped at the next open.
        db.0.execute(
            "INSERT INTO activity(session_id,data,bytes) VALUES('quiet',x'ff00',2)",
            [],
        )
        .unwrap();
        drop(db);
        let db = open(dir.path());
        assert_eq!(
            last(&db, "quiet"),
            Some(("late.swift".into(), "read".into(), 10_000))
        );
    }

    #[test]
    fn deleting_a_task_forgets_its_last_touch() {
        let (_dir, db) = fixture();
        append(
            &db,
            &[event("quiet", "claude_hooks", "read", "a.swift", 10)],
        );
        let mut session = db.session("quiet").unwrap();
        session.state = "failed".into();
        db.save_session(&session).unwrap();
        db.delete_session("quiet").unwrap();
        let left: i64 =
            db.0.query_row(
                "SELECT count(*) FROM metadata WHERE key LIKE 'last_touch:%'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(left, 0);
        assert!(db.snapshot().unwrap()["last_touches"]
            .as_object()
            .unwrap()
            .is_empty());
    }

    /// XP4: an `outside` record with a file is a touch in its place; it never
    /// makes the watcher's edit of the same path in the workspace an echo.
    #[test]
    fn an_outside_touch_names_its_place_and_never_echoes() {
        let (_dir, db) = fixture();
        let mut outside = event("quiet", "claude_hooks", "outside", "src/a.rs", 10);
        outside.value = "edit".into();
        outside.place = Some(crate::place::PlaceRef {
            project: "other".into(),
            checkout: crate::place::Checkout::Folder,
        });
        append(&db, &[outside]);
        let snapshot = db.snapshot().unwrap();
        let touch = &snapshot["last_touches"]["quiet"];
        assert_eq!(touch["kind"], "edit");
        assert_eq!(
            touch["place"],
            json!({"project": "other", "checkout": "folder"})
        );
        let counted = crate::outside::all(&db.0).unwrap();
        assert_eq!(counted["quiet"].edits, 1);
        assert_eq!(counted["quiet"].project.as_deref(), Some("other"));
        // The task's own file of the same name, a moment later, is the newest touch.
        append(
            &db,
            &[event("quiet", "workspace_watch", "edit", "src/a.rs", 11)],
        );
        let snapshot = db.snapshot().unwrap();
        let touch = &snapshot["last_touches"]["quiet"];
        assert_eq!((touch["at"].as_i64(), touch.get("place")), (Some(11), None));
        // N10's file-less record moves nothing.
        let mut count = event("quiet", "claude_hooks", "outside", "src/b.rs", 12);
        count.file_id = None;
        count.value = "read".into();
        append(&db, &[count]);
        assert_eq!(last(&db, "quiet").unwrap().2, 11);
    }
}
