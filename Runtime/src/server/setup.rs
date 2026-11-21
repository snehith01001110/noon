//! FD1–FD2: the control loop's side of `project.inspect` and `project.setup`
//! (`crate::project_setup`), and `project.add`, which a finished setup ends
//! with. The inspection runs on the inspection lane; the setup on its own
//! worker; the registration here, on the control loop, as `project.add`.

use super::{Request, Server};
use crate::{
    project_setup::{job, journal},
    protocol, workspace,
};
use anyhow::Result;
use serde::Deserialize;
use serde_json::{json, Value};
use std::path::Path;

/// Whether a method is one of this module's.
pub(super) fn handles(method: &str) -> bool {
    matches!(
        method,
        "project.inspect" | "project.setup" | "project.setup.operation" | "project.setup.cancel"
    )
}

impl Server {
    /// `project.add`: identifies the repository and registers it (or finds it
    /// registered); a re-added folder keeps its map settings (SM27).
    pub(super) fn add_project(&self, path: &str) -> Result<Value> {
        let (root, common) = workspace::identify(path)?;
        let id =
            crate::repository_identity::register(&self.db.0, &root, &common, &self.db.sessions()?)?;
        self.db.0.execute(
            "DELETE FROM metadata WHERE key=?1",
            [format!("removed_project:{id}")],
        )?;
        Ok(json!({ "id": id }))
    }

    /// The four methods. None when the reply comes later (an inspection on
    /// its lane).
    pub(super) fn project_setup(&mut self, request: &Request) -> Option<Result<Value>> {
        if request.version != protocol::VERSION {
            return Some(Err(anyhow::anyhow!("unsupported protocol version")));
        }
        if let Err(error) = protocol::nonempty(&request.id, "request id", 128) {
            return Some(Err(error));
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Inspect {
            path: String,
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Operation {
            operation_id: String,
        }
        let parsed = |value: &Value| -> Result<String> {
            Ok(serde_json::from_value::<Operation>(value.clone())?.operation_id)
        };
        match request.method.as_str() {
            "project.inspect" => {
                let inspected = (|| -> Result<()> {
                    let p: Inspect = serde_json::from_value(request.params.clone())?;
                    // Its own lane: one inspect at a time, beside the shared two.
                    if self.inspecting_folder().is_some() {
                        return Err(protocol::Busy("Another folder is being inspected").into());
                    }
                    let ceiling = crate::project_setup::ceiling();
                    let key = self.next_inspection;
                    self.queue_inspection(request.id.clone(), move || {
                        Ok(crate::project_setup::inspect(&p.path, ceiling).to_json())
                    })?;
                    self.setups.inspecting = Some(key);
                    Ok(())
                })();
                inspected.err().map(Err)
            }
            "project.setup" => Some((|| {
                let p: job::Request = serde_json::from_value(request.params.clone())?;
                let backups = self.dir.join("project-setup");
                let database = self.dir.join("atlas.sqlite3");
                self.setups.start(p, database, backups)
            })()),
            "project.setup.operation" => {
                Some(parsed(&request.params).map(|id| self.setups.get(&id)))
            }
            "project.setup.cancel" => Some(
                parsed(&request.params).map(|id| json!({ "cancelled": self.setups.cancel(&id) })),
            ),
            _ => Some(Err(anyhow::anyhow!("unknown method: {}", request.method))),
        }
    }

    /// The running `project.inspect`'s key, while its job runs.
    fn inspecting_folder(&self) -> Option<u64> {
        self.setups
            .inspecting
            .filter(|key| self.inspections.contains_key(key))
    }

    /// The inspections holding the two shared slots: all but a `project.inspect`
    /// and the `tools.check`s (SP6).
    pub(super) fn shared_inspections(&self) -> usize {
        self.inspections.len()
            - usize::from(self.inspecting_folder().is_some())
            - self.running_tools_checks().len()
            - self.running_searches()
    }

    /// Each loop: a setup whose first commit is made enters as `project.add`
    /// makes a project; its journal goes.
    pub(super) fn settle_setups(&mut self) {
        for (record, operation_id) in self.setups.due() {
            let root = record
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .root
                .clone();
            let added = root
                .as_deref()
                .ok_or_else(|| anyhow::anyhow!("no folder"))
                .and_then(|root| self.add_project(&root.to_string_lossy()));
            journal::remove_journal(&self.db.0, &operation_id, &self.dir.join("project-setup"));
            let mut record = record.lock().unwrap_or_else(|e| e.into_inner());
            record.finished_at = Some(protocol::now());
            match added {
                Ok(project) => {
                    record.project = Some(project);
                    record.state = "done";
                }
                Err(error) => {
                    record.state = "failed";
                    record.reason = Some("register_failed".into());
                    record.detail = Some(format!("{error:#}"));
                }
            }
        }
    }

    /// At start: the setups a previous runtime left (`journal::sweep`).
    pub(super) fn sweep_setups(&mut self) -> Result<()> {
        let backups = self.dir.join("project-setup");
        let records = journal::sweep(&self.db.0, &backups, |root: &Path| {
            self.add_project(&root.to_string_lossy())
        })?;
        for record in records {
            self.setups.insert(record);
        }
        Ok(())
    }
}
