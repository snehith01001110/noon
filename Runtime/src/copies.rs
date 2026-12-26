//! XP6: a task's copies of other projects. A task started with `also` gets one
//! more session record per extra project: its own id, so its workspace is
//! `<data>/workspaces/<id>` on `atlas/<id>` and every ownership check holds as it
//! is; `copy_of` names the task. A copy has no process: it mirrors its task's
//! state, and review, merge, cleanup, reconciliation, files, the code graph's
//! overlay and forecasts take its id like any session's. A copy whose task is
//! gone (or whose `copy_of` an older runtime dropped) is an ordinary ended
//! session.
use crate::database::{Database, Session};
use anyhow::{bail, Result};
use rusqlite::{params, Connection};
use serde::Deserialize;

/// At most this many other projects a task works in.
pub const LIMIT: usize = 8;
/// The answer to a request that only a task's own process can take.
pub const NOT_THE_TASK: &str = "This workspace belongs to another task";

/// One extra project of `session.start`: the copy's id (minted by the app, as
/// the task's) and its project.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Also {
    pub id: String,
    pub project_id: String,
}

pub fn is_copy(session: &Session) -> bool {
    session.copy_of.is_some()
}

/// The copies of `task`, in the order they were made.
pub fn of(conn: &Connection, task: &str) -> Result<Vec<Session>> {
    let mut statement = conn.prepare_cached(
        "SELECT data FROM sessions WHERE json_extract(data,'$.copy_of')=?1 ORDER BY rowid",
    )?;
    let rows = statement.query_map([task], |r| r.get::<_, String>(0))?;
    let mut copies = Vec::new();
    for row in rows {
        copies.push(serde_json::from_str(&row?)?);
    }
    Ok(copies)
}

/// A copy's record: its project's workspace and branch from its own id, the
/// task's provider, program, integration and time, the task's first line (at
/// most 200 characters) as its title; no arguments, draft, scope, context or
/// prompt.
pub fn record(task: &Session, also: &Also, data: &std::path::Path) -> Session {
    let title: String = task
        .title
        .lines()
        .next()
        .unwrap_or("")
        .chars()
        .take(200)
        .collect();
    Session {
        id: also.id.clone(),
        project_id: also.project_id.clone(),
        title: if title.trim().is_empty() {
            "Task".into()
        } else {
            title
        },
        provider: task.provider.clone(),
        program: task.program.clone(),
        args: Vec::new(),
        workspace: data
            .join("workspaces")
            .join(&also.id)
            .to_string_lossy()
            .into_owned(),
        branch: format!("atlas/{}", also.id),
        state: "preparing".into(),
        created_at: task.created_at,
        exit_code: None,
        error: None,
        attention: false,
        archived: false,
        base_commit: None,
        draft_id: None,
        integration: task.integration.clone(),
        agent_state: None,
        requested_scope: None,
        requested_context: None,
        effective_prompt: None,
        resumes: 0,
        agent_tools: None,
        copy_of: Some(task.id.clone()),
        agent_options: Vec::new(),
        attachments: Vec::new(),
        agent_title: None,
        agent_title_source: None,
        agent_model: None,
        agent_effort: None,
        agent_choice_at: None,
        user_title: None,
        ended_at: None,
        push_target: None,
    }
}

/// The durable intent: the task and all its copies saved in one transaction
/// before any side effect.
pub fn save_intent(db: &Database, task: &Session, copies: &[Session]) -> Result<()> {
    let tx = db.0.unchecked_transaction()?;
    for session in std::iter::once(task).chain(copies) {
        let exists: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM sessions WHERE id=?1)",
            [&session.id],
            |r| r.get(0),
        )?;
        if exists || session.state != "preparing" {
            bail!("session id already belongs to a different launch");
        }
        tx.execute(
            "INSERT INTO sessions(id,project_id,data) VALUES(?1,?2,?3)",
            params![
                session.id,
                session.project_id,
                serde_json::to_string(session)?
            ],
        )?;
        tx.execute(
            "INSERT INTO events(session_id,at,state,detail) VALUES(?1,?2,?3,NULL)",
            params![session.id, crate::protocol::now(), session.state],
        )?;
    }
    // Only the task's process state is journaled.
    crate::activity::append(
        &tx,
        &crate::activity::Observation {
            session_id: task.id.clone(),
            project_id: task.project_id.clone(),
            at: crate::protocol::now(),
            source: "runtime".into(),
            kind: "process_state".into(),
            value: task.state.clone(),
            ..Default::default()
        },
    )?;
    tx.commit()?;
    Ok(())
}

/// One mirror: in the transaction that saves `task`, each of its copies takes
/// the task's state (where the transition rule allows it; a resume restarts an
/// ended copy), `archived`, and `attention: false`. A copy never gets a
/// `process_state` record. Nothing for a copy's own save.
pub fn mirror(tx: &Connection, task: &Session, resume: bool) -> Result<()> {
    if is_copy(task) {
        return Ok(());
    }
    for mut copy in of(tx, &task.id)? {
        // XP7: a copy cleaned up since stays ended when its task resumes.
        if resume && crate::workspace_cleanup_journal::fully_removed(tx, &copy.id)? {
            continue;
        }
        let before = (copy.state.clone(), copy.archived, copy.attention);
        if copy.state != task.state {
            let allowed = if resume {
                task.state == "running"
                    && matches!(copy.state.as_str(), "stopped" | "exited" | "interrupted")
            } else {
                validate_transition(Some(&copy.state), &task.state).is_ok()
            };
            if allowed {
                copy.state = task.state.clone();
            }
        }
        copy.archived = task.archived;
        copy.attention = false;
        if (copy.state.clone(), copy.archived, copy.attention) != before {
            tx.execute(
                "UPDATE sessions SET data=?2 WHERE id=?1",
                params![copy.id, serde_json::to_string(&copy)?],
            )?;
            if copy.state != before.0 {
                tx.execute(
                    "INSERT INTO events(session_id,at,state,detail) VALUES(?1,?2,?3,NULL)",
                    params![copy.id, crate::protocol::now(), copy.state],
                )?;
            }
        }
    }
    Ok(())
}

/// The session state machine (moved here from `database.rs`, at its limit).
pub fn validate_transition(old: Option<&str>, new: &str) -> Result<()> {
    let valid = match old {
        None => new == "preparing",
        Some("preparing") => matches!(
            new,
            "preparing" | "running" | "stopping" | "failed" | "interrupted"
        ),
        Some("running") => matches!(
            new,
            "running" | "stopping" | "stopped" | "exited" | "failed" | "interrupted"
        ),
        Some("stopping") => matches!(
            new,
            "stopping" | "stopped" | "exited" | "failed" | "interrupted"
        ),
        Some("exited" | "stopped" | "failed" | "interrupted") => old == Some(new),
        _ => false,
    };
    if !valid {
        bail!("invalid session transition: {old:?} -> {new}");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn task(db: &Database) -> (Session, Vec<Session>) {
        db.0.execute(
            "INSERT INTO projects VALUES('a','a','/a','/a/.git'),('b','b','/b','/b/.git'),('c','c','/c','/c/.git')",
            [],
        )
        .unwrap();
        let task: Session = serde_json::from_value(serde_json::json!({"id":"t","project_id":"a",
            "title":"Do this\nand that","provider":"Shell","program":"/bin/sh","args":["-c","true"],
            "workspace":"/d/workspaces/t","branch":"atlas/t","state":"preparing","created_at":5,"attention":false}))
        .unwrap();
        let data = std::path::Path::new("/d");
        let copies: Vec<Session> = ["b", "c"]
            .iter()
            .map(|p| {
                record(
                    &task,
                    &Also {
                        id: format!("copy-{p}"),
                        project_id: (*p).into(),
                    },
                    data,
                )
            })
            .collect();
        save_intent(db, &task, &copies).unwrap();
        (task, copies)
    }

    #[test]
    fn copies_mirror_their_task_and_journal_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let db = Database::open(&dir.path().join("atlas.sqlite3")).unwrap();
        let (mut task, copies) = task(&db);
        assert_eq!(copies[0].title, "Do this");
        assert_eq!(copies[0].workspace, "/d/workspaces/copy-b");
        assert_eq!(
            (copies[0].branch.as_str(), copies[0].args.len()),
            ("atlas/copy-b", 0)
        );
        assert_eq!(
            of(&db.0, "t")
                .unwrap()
                .iter()
                .map(|c| c.id.as_str())
                .collect::<Vec<_>>(),
            ["copy-b", "copy-c"]
        );
        for state in ["running", "stopping", "stopped"] {
            task.state = state.into();
            task.attention = true;
            db.save_session(&task).unwrap();
            assert!(of(&db.0, "t")
                .unwrap()
                .iter()
                .all(|c| c.state == state && !c.attention));
        }
        task.archived = true;
        db.save_session(&task).unwrap();
        assert!(of(&db.0, "t").unwrap().iter().all(|c| c.archived));
        // A resume restarts the ended copies with it.
        task.archived = false;
        task.state = "running".into();
        db.save_resumed_session(&Session {
            base_commit: Some("x".into()),
            ..task.clone()
        })
        .unwrap();
        assert!(of(&db.0, "t")
            .unwrap()
            .iter()
            .all(|c| c.state == "running" && !c.archived));
        // A copy's own save mirrors nothing; only the task's process state is journaled.
        let mut copy = of(&db.0, "t").unwrap().remove(0);
        copy.state = "stopping".into();
        db.save_session(&copy).unwrap();
        assert_eq!(of(&db.0, "t").unwrap()[1].state, "running");
        let journaled: i64 = db
            .0
            .query_row(
                "SELECT count(*) FROM activity WHERE session_id LIKE 'copy-%' AND json_extract(data,'$.kind')='process_state'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(journaled, 0);
        // A repeated intent is refused.
        assert!(save_intent(&db, &task, &copies).is_err());
    }

    /// XP8: the copies are working folders on both agents' command lines,
    /// never where they would swallow the prompt.
    #[test]
    fn copies_are_working_folders_on_both_command_lines() {
        let folders = vec![
            std::path::PathBuf::from("/w/one"),
            std::path::PathBuf::from("/w/two"),
        ];
        let mut claude = crate::provider::ClaudeObserver::new(
            "t",
            std::path::Path::new("/tmp"),
            Default::default(),
        )
        .unwrap();
        assert!(!claude.args("p").contains(&"--add-dir".to_string()));
        claude.add_dirs(folders.clone());
        let args = claude.args("do it");
        let at = args.iter().position(|a| a == "--add-dir").unwrap();
        assert_eq!(&args[at + 1..at + 4], ["/w/one", "/w/two", "--"]);
        assert_eq!(args.last().unwrap(), "do it");
        let resume = claude.resume_args();
        let at = resume.iter().position(|a| a == "--add-dir").unwrap();
        assert_eq!(&resume[at + 1..at + 4], ["/w/one", "/w/two", "--resume"]);
        let workspace = tempfile::tempdir().unwrap();
        let mut codex = crate::codex::Observer::new("t", workspace.path()).unwrap();
        assert!(!codex
            .hook_args()
            .unwrap()
            .contains(&"--add-dir".to_string()));
        codex.add_dirs(folders);
        let args = codex.args("do it").unwrap();
        let added: Vec<_> = args
            .windows(2)
            .filter(|w| w[0] == "--add-dir")
            .map(|w| w[1].clone())
            .collect();
        assert_eq!(added, ["/w/one", "/w/two"]);
        assert_eq!(&args[args.len() - 2..], ["--", "do it"]);
    }
}
