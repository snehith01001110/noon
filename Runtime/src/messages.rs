//! MG10: that one task's agent messaged another's, never what it said. Agents send each
//! other messages with their own tools; Noon doesn't carry them. Claude Code hands one
//! to the agent it is for as a prompt (also in the middle of a turn), and its prompt
//! hook then sees who sent it:
//!
//! `<cross-session-message from="uds:/tmp/cc-socks/5960.sock" from-name="…">`
//!
//! So the receiving task is the hook's own, and the sending one is the task whose
//! terminal the process with that id runs in (`server/messages.rs`): no name is matched,
//! and a message that never arrived isn't told. A message to a session that isn't a
//! task of Noon's, or from one, is no record, nor one to an agent's own subagent.
//!
//! A table of its own: an older runtime can't read the activity journal past a kind it
//! doesn't know, and never looks at this one.

use anyhow::Result;
use rusqlite::{params, Connection};
use serde_json::{json, Value};

/// The messages kept, the newest.
const KEPT: usize = 512;
/// The pairs of tasks a snapshot lists, the newest.
const PAIRS: usize = 128;

/// The process that sent the message a prompt is, of all it says only the opening tag.
pub fn sender(prompt: &str) -> Option<u32> {
    let rest = prompt
        .trim_start()
        .strip_prefix("<cross-session-message from=\"uds:")?;
    let socket = &rest[..rest.find('"').filter(|at| *at < 1_024)?];
    let name = socket.rsplit('/').next()?.strip_suffix(".sock")?;
    name.bytes()
        .all(|b| b.is_ascii_digit())
        .then(|| name.parse().ok())?
        .filter(|pid| *pid > 1)
}

pub fn migrate(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS agent_messages(seq INTEGER PRIMARY KEY AUTOINCREMENT,
             sender TEXT NOT NULL, recipient TEXT NOT NULL, at INTEGER NOT NULL)",
    )?;
    Ok(())
}

pub fn record(conn: &Connection, sender: &str, recipient: &str, at: i64) -> Result<()> {
    conn.execute(
        "INSERT INTO agent_messages(sender, recipient, at) VALUES(?1, ?2, ?3)",
        params![sender, recipient, at],
    )?;
    conn.execute(
        "DELETE FROM agent_messages WHERE seq <= (SELECT MAX(seq) FROM agent_messages) - ?1",
        [KEPT as i64],
    )?;
    Ok(())
}

/// A deleted task's messages, sent and received.
pub fn forget(conn: &Connection, id: &str) -> Result<()> {
    conn.execute(
        "DELETE FROM agent_messages WHERE sender=?1 OR recipient=?1",
        [id],
    )?;
    Ok(())
}

/// The snapshot's `messages`: each pair's count and newest time, the newest pair first.
pub fn listed(conn: &Connection) -> Result<Value> {
    let mut statement = conn.prepare_cached(
        "SELECT sender, recipient, COUNT(*), MAX(at) FROM agent_messages
         WHERE sender IN (SELECT id FROM sessions) AND recipient IN (SELECT id FROM sessions)
         GROUP BY sender, recipient ORDER BY MAX(seq) DESC LIMIT ?1",
    )?;
    let rows = statement.query_map([PAIRS as i64], |r| {
        Ok(
            json!({"from": r.get::<_, String>(0)?, "to": r.get::<_, String>(1)?,
                  "count": r.get::<_, i64>(2)?, "at": r.get::<_, i64>(3)?}),
        )
    })?;
    Ok(Value::Array(rows.collect::<rusqlite::Result<_>>()?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_messages_opening_tag_names_its_sender() {
        let from =
            |from: &str| format!("<cross-session-message from=\"{from}\" from-name=\"x\">\nhi");
        assert_eq!(sender(&from("uds:/tmp/cc-socks/5960.sock")), Some(5960));
        assert_eq!(sender(&format!("\n{}", from("uds:/p/71.sock"))), Some(71));
        for other in [
            "uds:/tmp/cc-socks/x.sock",
            "uds:/tmp/cc-socks/.sock",
            "uds:/tmp/cc-socks/+12.sock",
            "uds:/tmp/cc-socks/0.sock",
            "uds:/tmp/cc-socks/99999999999.sock",
            "uds:/tmp/cc-socks/12",
            "agent",
            "",
        ] {
            assert_eq!(sender(&from(other)), None, "{other}");
        }
        let quoted = format!("Look at {}", from("uds:/tmp/cc-socks/5960.sock"));
        assert_eq!(sender(&quoted), None);
        assert_eq!(sender("<agent-message from=\"a1\">"), None);
        assert_eq!(sender("<cross-session-message from=\"uds:/tmp"), None);
        assert_eq!(sender(""), None);
    }

    #[test]
    fn pairs_are_counted_newest_first_and_old_messages_go() {
        let dir = tempfile::tempdir().unwrap();
        let db = crate::database::Database::open(&dir.path().join("atlas.sqlite3")).unwrap();
        let conn = &db.0;
        let project = "INSERT INTO projects VALUES('p','p','/fixture/p','/fixture/p/.git')";
        conn.execute(project, []).unwrap();
        for id in ["me", "a", "b"] {
            let session = serde_json::from_value(json!({
                "id": id, "project_id": "p", "title": "t", "provider": "test", "program": "true",
                "args": [], "workspace": "/w", "branch": "b", "state": "preparing",
                "created_at": 0, "exit_code": null, "error": null, "attention": false,
            }));
            db.save_session(&session.unwrap()).unwrap();
        }
        assert_eq!(listed(conn).unwrap(), json!([]));
        record(conn, "a", "b", 1).unwrap();
        record(conn, "a", "b", 5).unwrap();
        record(conn, "b", "a", 3).unwrap();
        // A task Noon no longer has isn't listed.
        record(conn, "gone", "a", 9).unwrap();
        assert_eq!(
            listed(conn).unwrap(),
            json!([{"from": "b", "to": "a", "count": 1, "at": 3},
                   {"from": "a", "to": "b", "count": 2, "at": 5}])
        );
        for at in 0..KEPT as i64 {
            record(conn, "me", "a", at).unwrap();
        }
        let count: i64 = conn
            .query_row("SELECT COUNT(*) FROM agent_messages", [], |r| r.get(0))
            .unwrap();
        assert_eq!(count, KEPT as i64);
        assert_eq!(listed(conn).unwrap().as_array().unwrap().len(), 1);
    }
}
