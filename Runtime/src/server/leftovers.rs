//! NL7: each project's repository looked through for what no task answers for
//! (`crate::repository_leftovers`): soon after the start and every hour, one project at a
//! time, only while nothing works in a repository. What may be work becomes a removed
//! task, which the sweep deletes if it holds nothing and Workspace Cleanup lists if it does.

use super::auto_free::{metadata, set_metadata};
use super::*;
use crate::repository_leftovers::{self, Found, Known};
use crate::workspace_discard::Left;
use std::collections::{BTreeMap, HashMap, HashSet};

/// What this Noon's removals couldn't take, by task (JSON: `{project, tip}`).
const LEFT: &str = "left_behind";
/// A task of an earlier data folder whose workspace isn't there: only the user deletes it.
pub(super) const AWAY: &str = "workspace_away:";

#[derive(serde::Serialize, serde::Deserialize)]
struct Noted {
    project: String,
    tip: Option<String>,
}

#[derive(Default)]
pub(super) struct Leftovers {
    /// When each project was last looked through, in this runtime.
    looked: HashMap<String, Instant>,
    running: bool,
    /// Made tasks again in this runtime: once is enough if something can't go.
    adopted: HashSet<String>,
    /// NL8: when the workspaces folder was last looked through for what is no task's.
    strays_looked: Option<Instant>,
    strays: Option<std::thread::JoinHandle<bool>>,
}

pub(super) struct Settled {
    project: String,
    found: Result<Found>,
}

const EVERY: Duration = Duration::from_secs(60 * 60);

impl Server {
    fn left_behind(&self) -> Result<BTreeMap<String, Noted>> {
        Ok(metadata(&self.db, LEFT)?
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_default())
    }
    fn change_left(&self, change: impl FnOnce(&mut BTreeMap<String, Noted>)) -> Result<()> {
        let mut noted = self.left_behind()?;
        change(&mut noted);
        set_metadata(&self.db, LEFT, &serde_json::to_string(&noted)?)
    }
    /// A removal ended and couldn't take these: noted before the tasks' records go.
    pub(super) fn note_left(&self, left: &[Left]) -> Result<()> {
        if left.is_empty() {
            return Ok(());
        }
        let mut add = Vec::new();
        for left in left {
            let project = self.db.session(&left.id)?.project_id;
            let tip = left.tip.clone();
            add.push((left.id.clone(), Noted { project, tip }));
        }
        self.change_left(|noted| noted.extend(add))
    }

    /// Looks through the next project that is due; whether one was started or is running.
    /// The caller made sure that nothing works in a repository.
    pub(super) fn leftovers_tick(&mut self) -> Result<bool> {
        if self.leftovers.running {
            return Ok(true);
        }
        let every =
            super::auto_free::millis("ATLAS_TEST_LEFTOVERS_EVERY_MS", EVERY.as_millis() as u64);
        let projects: Vec<String> = self
            .db
            .0
            .prepare_cached("SELECT id FROM projects ORDER BY id")?
            .query_map([], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        let due = |id: &String| {
            self.leftovers
                .looked
                .get(id)
                .is_none_or(|at| at.elapsed() >= every)
        };
        let Some(project) = projects.into_iter().find(due) else {
            return Ok(false);
        };
        self.leftovers
            .looked
            .insert(project.clone(), Instant::now());
        // Not confirmed, or its folder is away: the next time.
        let Ok(repository) = crate::repository_identity::load_record(&self.db.0, &project) else {
            return Ok(false);
        };
        if repository.validate_directories().is_err() {
            return Ok(false);
        }
        let mut known = Known {
            tasks: Default::default(),
            freed: Vec::new(),
            left: self
                .left_behind()?
                .into_iter()
                .filter(|(_, noted)| noted.project == project)
                .map(|(id, noted)| (id, noted.tip))
                .collect(),
        };
        for session in self.db.sessions()? {
            known.tasks.insert(session.id.clone());
            if session.project_id == project
                && !session.archived
                && crate::workspace_cleanup_journal::fully_removed(&self.db.0, &session.id)?
            {
                let into = crate::workspace_cleanup_preview::merged_into(&self.db.0, &session.id)?;
                known.freed.push((session, into));
            }
        }
        let (data, tx) = (self.dir.clone(), self.tx.clone());
        std::thread::Builder::new()
            .name("atlas-leftovers".into())
            .spawn(move || {
                let deadline = Instant::now() + Duration::from_secs(120);
                let found = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    repository_leftovers::settle(&repository, &data, &known, deadline)
                }))
                .unwrap_or_else(|_| Err(anyhow::anyhow!("The look ended unexpectedly")));
                let _ = tx.send(Message::Leftovers(Box::new(Settled { project, found })));
            })?;
        self.leftovers.running = true;
        Ok(true)
    }

    /// NL8: `crate::workspace_strays`, once after the start and every hour, while no task
    /// runs. What it renames away is deleted as a removed task's files are.
    pub(super) fn strays_tick(&mut self) -> Result<()> {
        if let Some(looked) = self.leftovers.strays.take_if(|thread| thread.is_finished()) {
            if looked.join().unwrap_or(false) {
                self.discards.look_again();
            }
        }
        let every =
            super::auto_free::millis("ATLAS_TEST_LEFTOVERS_EVERY_MS", EVERY.as_millis() as u64);
        if self.leftovers.strays.is_some()
            || !self.runners.is_empty()
            || !self.discards.idle()
            || self
                .leftovers
                .strays_looked
                .is_some_and(|at| at.elapsed() < every)
        {
            return Ok(());
        }
        self.leftovers.strays_looked = Some(Instant::now());
        let tasks = self.db.sessions()?.into_iter().map(|s| s.id).collect();
        let (data, now) = (self.dir.clone(), crate::auto_free::now());
        self.leftovers.strays = Some(
            std::thread::Builder::new()
                .name("atlas-strays".into())
                .spawn(move || {
                    let deadline = Instant::now() + Duration::from_secs(120);
                    crate::workspace_strays::sweep(&data, &tasks, now, deadline).unwrap_or_else(
                        |error| {
                            diag!("looking through the workspaces folder: {error:#}");
                            false
                        },
                    )
                })?,
        );
        Ok(())
    }

    pub(super) fn leftovers_done(&mut self, done: Settled) -> Result<()> {
        self.leftovers.running = false;
        let found = match done.found {
            Ok(found) => found,
            Err(error) => {
                diag!("what is left in project {}: {error:#}", done.project);
                return Ok(());
            }
        };
        let here: bool = self.db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM projects WHERE id=?1)",
            [&done.project],
            |r| r.get(0),
        )?;
        if !found.settled.is_empty() {
            self.change_left(|noted| noted.retain(|id, _| !found.settled.contains(id)))?;
        }
        for orphan in found.orphans.into_iter().filter(|_| here) {
            // Its task may have been started meanwhile.
            if self.db.session(&orphan.id).is_ok()
                || !self.leftovers.adopted.insert(orphan.id.clone())
            {
                continue;
            }
            diag!("{} is left of a task that is gone", orphan.id);
            let session: Session = serde_json::from_value(json!({
                "id": orphan.id,
                "project_id": done.project,
                "title": orphan.title.unwrap_or_else(|| "A removed task".into()),
                "provider": "Shell",
                "program": "",
                "args": [],
                "workspace": self.dir.join("workspaces").join(&orphan.id),
                "branch": format!("atlas/{}", orphan.id),
                "state": "exited",
                "created_at": protocol::now(),
                "exit_code": null,
                "error": null,
                "attention": false,
                "archived": true,
                "base_commit": orphan.commit,
            }))?;
            if orphan.away {
                set_metadata(&self.db, &format!("{AWAY}{}", orphan.id), "1")?;
            }
            self.db.adopt_leftover(&session)?;
            self.auto_free_soon();
        }
        Ok(())
    }
}
