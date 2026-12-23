//! NL5: the finished tasks whose workspaces are still here, and why: what
//! `workspace.auto_free.get` lists. The scheduler's looks (`auto_free.rs`) fill it;
//! they are kept in the metadata, so that a restart knows them. A task the user
//! removed, or whose project they removed, is here as long as it holds work: nowhere
//! else shows it.

use super::auto_free::{metadata, set_metadata};
use super::*;
use crate::auto_free::{self, Seen};

const LOOK: &str = "auto_free_look:";
const KEEP: &str = "auto_free_keep:";

/// Whether only the user can settle what this look found: it would stay for ever.
fn asks(seen: &Seen) -> bool {
    !matches!(seen.code.as_deref(), None | Some("in_use" | "busy"))
}

impl Server {
    /// The looks of an earlier runtime, once.
    pub(super) fn restore_looks(&mut self) -> Result<()> {
        if std::mem::replace(&mut self.auto_free.restored, true) {
            return Ok(());
        }
        let mut statement = self.db.0.prepare(
            "SELECT key,value FROM metadata WHERE key >= ?1 AND key < 'auto_free_look;'",
        )?;
        let rows = statement
            .query_map([LOOK], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        for (key, value) in rows {
            if let Ok(seen) = serde_json::from_str(&value) {
                self.auto_free.seen.insert(key[LOOK.len()..].into(), seen);
            }
        }
        Ok(())
    }

    pub(super) fn remember_look(&mut self, id: &str, seen: Seen) {
        let kept = serde_json::to_string(&seen)
            .map_err(anyhow::Error::from)
            .and_then(|seen| set_metadata(&self.db, &format!("{LOOK}{id}"), &seen));
        if let Err(error) = kept {
            diag!("the look at {id} wasn't kept: {error:#}");
        }
        self.auto_free.seen.insert(id.to_owned(), seen);
    }

    /// One row a task, its copies in other projects counted with it. `asks`: it waits
    /// for the user, who hasn't said to keep it as it is.
    pub(super) fn finished_tasks(&self) -> Result<Vec<Value>> {
        let sessions = self.db.sessions()?;
        let now = auto_free::now();
        let mut rows = Vec::new();
        let known: std::collections::HashSet<&str> =
            sessions.iter().map(|s| s.id.as_str()).collect();
        for task in sessions.iter().filter(|s| {
            s.copy_of
                .as_ref()
                .is_none_or(|task| !known.contains(task.as_str()))
        }) {
            if !matches!(
                task.state.as_str(),
                "stopped" | "exited" | "failed" | "interrupted"
            ) || self.runners.contains_key(&task.id)
            {
                continue;
            }
            let deleting = self.discard_confirmed(&task.id)?;
            let members: Vec<(&Session, &Seen)> = sessions
                .iter()
                .filter(|s| s.id == task.id || s.copy_of.as_ref() == Some(&task.id))
                .filter_map(|s| Some((s, self.auto_free.seen.get(&s.id)?)))
                .collect();
            if members.is_empty() && !deleting {
                continue;
            }
            let bytes: u64 = members.iter().filter_map(|(_, seen)| seen.bytes).sum();
            // None when one of them couldn't be read: that isn't nothing.
            let sum = |part: fn(&Seen) -> Option<u64>| {
                members
                    .iter()
                    .map(|(_, seen)| part(seen))
                    .sum::<Option<u64>>()
            };
            // What was found before the user removed it waits for the next look.
            let asks = |seen: &Seen| asks(seen) && (seen.removed || !task.archived);
            // What waits for the user comes before what passes.
            let why = members
                .iter()
                .find(|(_, seen)| asks(seen))
                .or_else(|| members.iter().find(|(_, seen)| seen.kept.is_some()));
            let mut kept_so = false;
            for (session, seen) in members.iter().filter(|(_, seen)| asks(seen)) {
                let kept = metadata(&self.db, &format!("{KEEP}{}", session.id))?;
                kept_so = kept.is_some_and(|kept| kept == seen.holds);
                if !kept_so {
                    break;
                }
            }
            // A task still in the list is the user's to come back to for a day.
            let ended = task.ended_at.unwrap_or(task.created_at);
            let left = task.archived || now.saturating_sub(ended) >= auto_free::DAY_MS;
            let waits = members.iter().any(|(_, seen)| asks(seen));
            rows.push(json!({
                "session_id": task.id,
                "title": task.title.lines().next().unwrap_or_default().chars().take(120).collect::<String>(),
                "project_id": task.project_id,
                "project": self.project_name(&task.project_id),
                "removed": task.archived,
                "deleting": deleting,
                "bytes": bytes,
                "commits": sum(|seen| seen.commits),
                "files": sum(|seen| seen.files),
                "code": why.and_then(|(_, seen)| seen.code.as_deref()),
                "reason": why.and_then(|(_, seen)| seen.kept.as_deref()),
                "kept": kept_so,
                "asks": !deleting && waits && !kept_so && left,
                "ended_at": ended,
            }));
        }
        Ok(rows)
    }

    /// `workspace.auto_free.keep {id, keep}`: the user leaves a finished task as it is.
    /// It isn't asked about again until somebody works in it.
    pub(super) fn keep_finished(&mut self, params: &Value) -> Result<()> {
        let id = field(params, "id")?;
        let keep = params["keep"].as_bool().context("keep must be a boolean")?;
        self.refuse_copy(id)?;
        self.restore_looks()?;
        for each in self.with_copies(id)? {
            let key = format!("{KEEP}{each}");
            match self.auto_free.seen.get(&each).filter(|_| keep) {
                Some(seen) => set_metadata(&self.db, &key, &seen.holds)?,
                None => {
                    self.db
                        .0
                        .execute("DELETE FROM metadata WHERE key=?1", [&key])?;
                }
            }
        }
        Ok(())
    }
}
