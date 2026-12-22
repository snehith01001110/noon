//! GP3: a project's repository operations (fetch, pull, push, switch), and PL12's
//! push of a task's branch (`session.branch.push`) and its status
//! (`session.branch.status`), on the same worker, sign-in rules and output.

use super::*;

impl Server {
    /// GP3: `project.repository.operate`. Checks what the control loop knows
    /// (another operation, merges, workspace cleanup) and refuses at once, or
    /// starts the operation on a worker of its own, which replies once Git's
    /// state is checked (`started` or `refused`) and runs on.
    pub(super) fn repository_operate(&mut self, request: &Request) -> Result<Option<Value>> {
        if request.version != protocol::VERSION {
            bail!("unsupported protocol version");
        }
        protocol::nonempty(&request.id, "request id", 128)?;
        let (project, kind) = if request.method == "session.branch.push" {
            self.branch_push(&request.params)?
        } else {
            crate::git_panel::parse_operate(&request.params)?
        };
        self.db.require_visible_project(&project)?;
        let (kind, expected) = match kind {
            Ok(found) => found,
            Err(refusal) => return Ok(Some(refusal)),
        };
        let refused =
            |reason: &str, detail: &str| Ok(Some(crate::git_panel::refused(reason, detail)));
        if self.repository_operating(&project, false) {
            return refused(
                "busy",
                "Another fetch, pull, push or switch is running in this project; wait for it or cancel it",
            );
        }
        if self.saving_in_project(&project, false) {
            return refused(
                "busy",
                "A file is being saved in this project's checkout; try again in a moment",
            );
        }
        if self.merging && kind.conflicts_with_merge() {
            return refused(
                "merging",
                "A merge is in progress; try again when it finishes",
            );
        }
        for pending in self.reconciling.values() {
            if self.db.session(pending)?.project_id == project {
                return refused(
                    "workspace_operation",
                    "A workspace cleanup or recovery is running in this project; try again when it finishes",
                );
            }
        }
        let (root, common): (String, String) = self.db.0.query_row(
            "SELECT path,common_dir FROM projects WHERE id=?1",
            [&project],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        // A task's push runs in its workspace (its hooks see the pushed commit).
        let root = match &kind {
            crate::git_panel::Kind::PushTask(task) => task.workspace.clone(),
            _ => root,
        };
        let record = Arc::new(std::sync::Mutex::new(crate::git_panel::Record::new(kind)));
        let cancel = Arc::new(AtomicBool::new(false));
        // The project's previous update marker and output (a reported
        // failure kept across restarts) give way to this operation.
        let data = crate::git_panel::markers_folder(&self.dir);
        crate::git_panel::forget(&data, &project);
        let job = crate::git_panel::Job {
            root: PathBuf::from(root),
            common: PathBuf::from(common),
            project: project.clone(),
            data,
            record: Arc::clone(&record),
            cancel: Arc::clone(&cancel),
            expected,
        };
        // A fetch of Noon's own in this project stops first (they'd contend for refs).
        let gate = self.upstream.give_way(&project);
        let tx = self.tx.clone();
        let reply_id = request.id.clone();
        let project_id = project.clone();
        let thread = std::thread::Builder::new()
            .name("atlas-repository".into())
            .spawn(move || {
                let replied = std::cell::Cell::new(false);
                let started = |result: Result<Value>| {
                    replied.set(true);
                    let _ = tx.send(Message::Repository(
                        project_id.clone(),
                        Some(Response::new(reply_id.clone(), result)),
                    ));
                };
                let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    drop(gate.lock().unwrap_or_else(|p| p.into_inner()));
                    crate::git_panel::run(job, started)
                }));
                if outcome.is_err() && !replied.get() {
                    let _ = tx.send(Message::Repository(
                        project_id.clone(),
                        Some(Response::new(
                            reply_id.clone(),
                            Err(anyhow::anyhow!(
                                "The repository operation ended unexpectedly"
                            )),
                        )),
                    ));
                }
                let _ = tx.send(Message::Repository(project_id, None));
            })?;
        self.repository_operations.insert(
            project,
            RepositoryOperation {
                record,
                cancel,
                thread: Some(thread),
            },
        );
        Ok(None)
    }
    /// PL12: `session.branch.push`'s request as a repository operation of the task's
    /// project: the task's branch at the commit shown to `refs/heads/<branch>` on the
    /// remote, confirmed, never forced. The destination is recorded on the task.
    fn branch_push(&mut self, params: &Value) -> Result<(String, crate::git_panel::Parsed)> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Push {
            id: String,
            remote: String,
            branch: String,
            expected_head: String,
            #[serde(default)]
            confirmed: bool,
        }
        let p: Push = serde_json::from_value(params.clone())?;
        let session = self.db.session(&p.id)?;
        if !(p.expected_head.len() == 40 || p.expected_head.len() == 64)
            || !p.expected_head.bytes().all(|b| b.is_ascii_hexdigit())
        {
            bail!("expected_head must be a full commit id");
        }
        for name in [&p.remote, &p.branch] {
            if name.is_empty()
                || name.len() > 200
                || name.starts_with('-')
                || name.chars().any(|c| c.is_control() || c == ' ')
            {
                bail!("remote and branch must be names without spaces or control characters");
            }
        }
        if !p.confirmed {
            return Ok((
                session.project_id,
                Err(crate::git_panel::refused(
                    "not_confirmed",
                    "Confirm the push; nothing was changed",
                )),
            ));
        }
        // The destination is recorded once the push succeeds (`branch_pushed`).
        let kind = crate::git_panel::Kind::PushTask(crate::git_panel::TaskPush {
            session_id: session.id.clone(),
            workspace: session.workspace.clone(),
            branch_ref: format!("refs/heads/{}", session.branch),
            commit: p.expected_head,
            remote: p.remote,
            destination: p.branch,
        });
        Ok((
            session.project_id,
            Ok((kind, crate::git_panel::Expected::default())),
        ))
    }

    /// PL12: where a task's work stands on its remote: what was pushed and the
    /// commits since, the remote's web address source (its URL without credentials),
    /// and whether the task's changes are already in the remote's branch.
    pub(super) fn branch_status(&mut self, request: &Request) -> Result<()> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Status {
            id: String,
        }
        let p: Status = serde_json::from_value(request.params.clone())?;
        let session = self.db.session(&p.id)?;
        let (root, common): (String, String) = self.db.0.query_row(
            "SELECT path,common_dir FROM projects WHERE id=?1",
            [&session.project_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        self.upstream.changes_shown(&session.project_id);
        let id = request.id.clone();
        self.queue_inspection(id, move || {
            crate::branch_status::read(Path::new(&root), Path::new(&common), &session)
        })
    }

    /// PL12: when a project's operation ends, a task's successful push records its
    /// destination on the task; a refused or failed one leaves the task as it was.
    pub(super) fn branch_pushed(&mut self, project: &str) -> Result<()> {
        let Some(operation) = self.repository_operations.get(project) else {
            return Ok(());
        };
        let record = operation.record.lock().unwrap_or_else(|e| e.into_inner());
        let crate::git_panel::Kind::PushTask(task) = &record.kind else {
            return Ok(());
        };
        if record.state != "succeeded" {
            return Ok(());
        }
        let id = task.session_id.clone();
        let target = crate::database::PushTarget {
            remote: task.remote.clone(),
            branch: task.destination.clone(),
        };
        drop(record);
        let mut session = self.db.session(&id)?;
        if session.push_target.as_ref() != Some(&target) {
            session.push_target = Some(target);
            self.db.save_session(&session)?;
        }
        Ok(())
    }
}

impl Server {
    /// Whether a repository operation (GP3) runs in this project; with
    /// `merge_conflicts`, only one that can't run beside a merge (any but fetch).
    pub(super) fn repository_operating(&self, project: &str, merge_conflicts: bool) -> bool {
        self.repository_operations.get(project).is_some_and(|o| {
            o.thread.is_some()
                && (!merge_conflicts
                    || o.record
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .kind
                        .conflicts_with_merge())
        })
    }
    /// At shutdown: asks running Git writes to stop (SIGINT first, so Git
    /// removes its lock files and hook frameworks put set-aside changes back)
    /// and waits for them, at most 10 s. A worker still running after
    /// that is left to end on its own; its reply has no reader.
    pub(super) fn stop_git_writes(&mut self) {
        for write in self.git_writes.values() {
            write.cancel.store(true, Ordering::SeqCst);
        }
        // Saves (ED0) stop before their file takes the new content, removing
        // their temporary file; one already past that point finishes.
        for write in self.file_writes.values() {
            write.cancel.store(true, Ordering::SeqCst);
        }
        // Repository operations (GP3) are stopped the same way; a setup's
        // commit finishes (the next start registers it).
        for operation in self.repository_operations.values() {
            operation.cancel.store(true, Ordering::SeqCst);
        }
        self.upstream.stop();
        self.setups.cancel_all();
        // A hook gets 5 s to clean up on SIGINT, then 2 s on SIGTERM. Shutdown
        // reaches here more than once; the wait is counted from the first.
        let deadline = *self
            .stop_deadline
            .get_or_insert_with(|| Instant::now() + Duration::from_secs(10));
        let running = |server: &Self| {
            server.upstream.is_running()
                || server.git_writes.values().any(|w| !w.thread.is_finished())
                || server.file_writes.values().any(|w| !w.thread.is_finished())
                || server
                    .repository_operations
                    .values()
                    .any(|o| o.thread.as_ref().is_some_and(|t| !t.is_finished()))
        };
        while running(self) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
        for (_, write) in self.git_writes.drain() {
            if write.thread.is_finished() {
                let _ = write.thread.join();
            }
        }
        for (_, write) in self.file_writes.drain() {
            if write.thread.is_finished() {
                let _ = write.thread.join();
            }
        }
        for operation in self.repository_operations.values_mut() {
            if operation.thread.as_ref().is_some_and(|t| t.is_finished()) {
                let _ = operation.thread.take().map(|t| t.join());
            }
        }
    }
}

impl Server {
    /// GP3 and GH1: `project.repository.status`, and the history's `.log`,
    /// `.commit` and `.commit_diff` (`crate::repository_history`): reads of the
    /// project's checkout on the inspection lane.
    pub(super) fn repository_inspect(&mut self, request: &Request) -> Result<()> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Status {
            id: String,
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Log {
            id: String,
            #[serde(default)]
            from: Option<String>,
            #[serde(default)]
            skip: usize,
            #[serde(default = "page")]
            limit: usize,
            #[serde(default)]
            count: bool,
        }
        fn page() -> usize {
            100
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Commit {
            id: String,
            sha: String,
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct CommitDiff {
            id: String,
            sha: String,
            file_id: String,
            #[serde(default)]
            highlight: bool,
        }
        let id = request.id.clone();
        let params = request.params.clone();
        let checkout = |server: &Self, project: &str| -> Result<(PathBuf, PathBuf)> {
            server.db.require_visible_project(project)?;
            let (root, common): (String, String) = server.db.0.query_row(
                "SELECT path,common_dir FROM projects WHERE id=?1",
                [project],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            Ok((PathBuf::from(root), PathBuf::from(common)))
        };
        match request.method.as_str() {
            "project.repository.status" => {
                let p: Status = serde_json::from_value(params)?;
                let (root, common) = checkout(self, &p.id)?;
                let sessions: std::collections::HashSet<String> = self
                    .db
                    .sessions()?
                    .into_iter()
                    .filter(|s| s.project_id == p.id)
                    .map(|s| s.id)
                    .collect();
                let operation = self
                    .repository_operations
                    .get(&p.id)
                    .map_or(Value::Null, |o| {
                        o.record
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .to_json(true)
                    });
                self.queue_inspection(id, move || {
                    crate::git_panel::status(&root, &common, &sessions, operation)
                })
            }
            "project.repository.log" => {
                let p: Log = serde_json::from_value(params)?;
                let (root, common) = checkout(self, &p.id)?;
                self.queue_inspection(id, move || {
                    crate::repository_history::log(
                        &root,
                        &common,
                        p.from.as_deref(),
                        p.skip,
                        p.limit,
                        p.count,
                    )
                })
            }
            "project.repository.commit" => {
                let p: Commit = serde_json::from_value(params)?;
                let (root, common) = checkout(self, &p.id)?;
                self.queue_inspection(id, move || {
                    crate::repository_history::commit(&root, &common, &p.sha)
                })
            }
            "project.repository.commit_diff" => {
                let p: CommitDiff = serde_json::from_value(params)?;
                let (root, common) = checkout(self, &p.id)?;
                self.queue_inspection(id, move || {
                    crate::repository_history::commit_diff(
                        &root,
                        &common,
                        &p.sha,
                        &p.file_id,
                        p.highlight,
                    )
                })
            }
            other => bail!("unknown method {other}"),
        }
    }

    /// GP3: at start, each project's update marker becomes its last operation:
    /// a stored outcome as is, an unknown one through `git_panel::recover` on
    /// a worker (the project is busy meanwhile).
    pub(super) fn restore_repository_operations(&mut self) {
        let folder = crate::git_panel::markers_folder(&self.dir);
        let Ok(entries) = std::fs::read_dir(&folder) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.extension().and_then(|e| e.to_str()) != Some("json") {
                continue;
            }
            let Some(marker) = crate::git_panel::read_marker(&path) else {
                continue;
            };
            let project = marker.project_id.clone();
            let Ok((root, common)) = self.db.0.query_row(
                "SELECT path,common_dir FROM projects WHERE id=?1",
                [&project],
                |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)),
            ) else {
                continue;
            };
            let record = Arc::new(std::sync::Mutex::new(crate::git_panel::record_from_marker(
                &folder, &marker,
            )));
            let cancel = Arc::new(AtomicBool::new(false));
            let thread = if marker.report.is_none() {
                let job = crate::git_panel::Job {
                    root: PathBuf::from(root),
                    common: PathBuf::from(common),
                    project: project.clone(),
                    data: folder.clone(),
                    record: Arc::clone(&record),
                    cancel: Arc::clone(&cancel),
                    expected: Default::default(),
                };
                let tx = self.tx.clone();
                let project_id = project.clone();
                std::thread::Builder::new()
                    .name("atlas-repository-recovery".into())
                    .spawn(move || {
                        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                            crate::git_panel::recover(job, marker)
                        }));
                        let _ = tx.send(Message::Repository(project_id, None));
                    })
                    .ok()
            } else {
                None
            };
            self.repository_operations.insert(
                project,
                RepositoryOperation {
                    record,
                    cancel,
                    thread,
                },
            );
        }
    }
}
