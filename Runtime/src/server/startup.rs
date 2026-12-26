//! SP6: the runtime's start, timed (`hello`'s `startup_ms` and the log), the
//! restoring of what an earlier runtime left (moved from `run`), and
//! `tools.check` on a lane of its own.

use super::{Message, Server};
use crate::{database::Database, protocol};
use anyhow::Result;
use serde_json::{json, Value};
use std::{
    path::{Path, PathBuf},
    time::Instant,
};

/// At most this many agent checks and skill listings at once; each is a few
/// seconds at most.
const TOOLS_CHECKS: usize = 4;

#[derive(Default)]
pub(super) struct Startup {
    /// What the start ran and how long each step took (ms), for `hello`.
    pub timings: Value,
    /// The running `tools.check`s' keys among the inspection jobs.
    tools_checks: Vec<u64>,
}

/// Each step's time from the previous one, and the total.
pub(super) struct Timer {
    begun: Instant,
    last: Instant,
    pub timings: Value,
}
impl Timer {
    pub fn new(begun: Instant, database: Value) -> Self {
        let mut timer = Self {
            begun,
            last: begun,
            timings: database,
        };
        timer.lap("database_ms");
        timer
    }
    pub fn lap(&mut self, step: &str) {
        let now = Instant::now();
        self.timings[step] = json!(ms(now - self.last));
        self.last = now;
    }
    pub fn finish(mut self) -> Value {
        self.timings["total_ms"] = json!(ms(self.begun.elapsed()));
        diag!("started in {}", self.timings);
        self.timings
    }
}

/// The database, fully checked unless the last runtime shut down cleanly
/// (`database_check`), and what the check took.
pub(super) fn open(dir: &Path) -> Result<(Database, Value)> {
    let unclean = !crate::database_check::take_clean_mark(dir);
    crate::workspace_discard::put_back_all(dir);
    crate::save_notes::sweep(dir);
    let opened = Database::open_with(&dir.join("atlas.sqlite3"), unclean)?;
    if let Err(error) = opened.0.forget_gone_tasks() {
        diag!("clearing what is left of deleted tasks: {error:#}");
    }
    if let Err(error) = crate::workspace_cleanup_journal::settle(&opened.0) {
        diag!("records of earlier cleanups weren't read: {error:#}");
    }
    Ok(opened)
}

fn ms(duration: std::time::Duration) -> f64 {
    crate::database_check::round(duration.as_secs_f64() * 1000.0)
}

impl Server {
    /// `tools.check` on its own lane (SP6): a read whose probes have 2 s
    /// deadlines each, so it never holds the control loop, and never takes
    /// one of the two shared inspection slots (Changes, files, the map).
    pub(super) fn tools_check(&mut self, id: &str) -> Result<()> {
        self.agent_lane(
            id,
            "Noon is already checking for agents; try again shortly",
            || Ok(crate::tools::check()),
        )
    }

    /// SK1: `agent.skills` shares the lane: a read of a few folders and one Git
    /// listing within 2 s, so a running map never refuses it.
    pub(super) fn agent_lane(
        &mut self,
        id: &str,
        busy: &'static str,
        operation: impl FnOnce() -> Result<Value> + Send + 'static,
    ) -> Result<()> {
        let running = self.running_tools_checks();
        self.startup
            .tools_checks
            .retain(|key| running.contains(key));
        if running.len() >= TOOLS_CHECKS {
            return Err(protocol::Busy(busy).into());
        }
        let key = self.next_inspection;
        self.queue_inspection(id.to_owned(), operation)?;
        self.startup.tools_checks.push(key);
        Ok(())
    }

    /// The clean-shutdown mark (`database_check`), left only while the named
    /// database files are still the ones this runtime opened: after a family
    /// replaced or linked elsewhere meanwhile, the next start runs the full
    /// check.
    pub(super) fn mark_clean_shutdown(&self) {
        let same = self
            .reconciliation_database
            .as_ref()
            .is_ok_and(|files| files.validate_connection(&self.db.0).is_ok());
        if !same {
            diag!("database files changed while serving; the next start runs the full check");
        } else if let Err(error) = crate::database_check::mark_clean(&self.dir) {
            diag!("clean shutdown not recorded: {error:#}");
        }
    }

    pub(super) fn running_tools_checks(&self) -> Vec<u64> {
        self.startup
            .tools_checks
            .iter()
            .copied()
            .filter(|key| self.inspections.contains_key(key))
            .collect()
    }

    /// After a new base (moved out of the control loop's `dispatch_live`): RB1, overlays
    /// of tasks this runtime no longer has go (a drop lost at a shutdown leaves one),
    /// and (RB2, from RB1's review) of tasks whose workspace a cleanup removed, as at
    /// startup, or (OG6) whose folder is gone. A task whose cleanup can't be read is
    /// kept.
    pub(super) fn retain_overlays(&mut self, project: &str) {
        match self.db.sessions() {
            Ok(sessions) => {
                let known = sessions
                    .into_iter()
                    .filter(|s| s.project_id == project)
                    .filter(|s| {
                        !crate::workspace_cleanup_journal::fully_removed(&self.db.0, &s.id)
                            .unwrap_or(false)
                            && !crate::coordination::triggers::folder_gone(Path::new(&s.workspace))
                    })
                    .map(|s| s.id)
                    .collect();
                self.codegraph.retain(project, known);
            }
            Err(error) => diag!("codegraph: {project}: the tasks couldn't be read: {error:#}"),
        }
    }

    /// What earlier runtimes left: retained workspaces followed, removed
    /// projects' map folders swept, publications, repository operations and
    /// setups restored, and unfinished merges classified before new ones.
    pub(super) fn restore(&mut self) -> Result<()> {
        // LM4 review: the tasks whose workspace remains are followed as ended (their
        // user's saves, Git panel writes and new bases reach the code graph).
        for session in self.db.sessions()? {
            // OG6: a folder deleted by hand isn't followed (back at the next start).
            if !crate::workspace_cleanup_journal::fully_removed(&self.db.0, &session.id)
                .unwrap_or(false)
                && !crate::coordination::triggers::folder_gone(Path::new(&session.workspace))
            {
                self.live.retain(
                    &session.id,
                    &session.project_id,
                    PathBuf::from(&session.workspace),
                );
            }
        }
        let known = self.db.sessions()?.into_iter().map(|s| s.id).collect();
        crate::conversation::sweep(&self.dir, &known);
        // Map folders of removed projects, and settings no version reads (CL4).
        let visible: std::collections::BTreeSet<String> = self
            .db
            .0
            .prepare("SELECT id FROM projects WHERE NOT EXISTS(SELECT 1 FROM metadata WHERE key='removed_project:' || projects.id)")?
            .query_map([], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        crate::architecture::jobs::sweep(&self.dir, &visible);
        // Publications from earlier runs come back off the control loop.
        self.architecture.restore();
        // GP3: updates a previous runtime left (it exited during a pull's merge
        // or a switch) are reported.
        self.restore_repository_operations();
        // FD2: setups a previous runtime left are finished or taken back.
        self.sweep_setups()?;
        // Classify merges left unfinished by a previous runtime before accepting new ones.
        let pending = crate::merge::pending(&self.db.0)?;
        if !pending.is_empty() {
            let mut rows = vec![];
            for row in pending {
                let common: String = self.db.0.query_row(
                    "SELECT common_dir FROM projects WHERE id=?1",
                    [row["project_id"].as_str().unwrap_or_default()],
                    |r| r.get(0),
                )?;
                rows.push((row, PathBuf::from(common)));
            }
            let database = self.dir.join("atlas.sqlite3");
            let tx = self.tx.clone();
            self.merging = true;
            std::thread::spawn(move || {
                crate::merge::recover(&database, rows);
                let _ = tx.send(Message::Merged);
            });
        }
        // AT1: files sent for tasks, before a waiting one starts with its own.
        self.sweep_attachments()?;
        // PA5: waiting tasks a stop left (a merge completed, a start begun).
        self.start_waiting_at_startup();
        Ok(())
    }
}
