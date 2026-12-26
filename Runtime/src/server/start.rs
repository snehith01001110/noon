//! `session.start` and `session.resume`: validating a launch, saving its intent,
//! preparing its workspace and launching its agent (moved out of server.rs whole
//! for XP6).
use super::*;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Start {
    id: String,
    project_id: String,
    title: String,
    provider: String,
    program: String,
    #[serde(default)]
    args: Vec<String>,
    #[serde(default)]
    draft_id: Option<String>,
    #[serde(default)]
    integration: Option<String>,
    #[serde(default)]
    requested_scope: Option<crate::task_scope::Scope>,
    #[serde(default)]
    requested_context: Option<crate::task_context::Context>,
    /// AC4: Noon's MCP tools for the agent (default true).
    #[serde(default)]
    agent_tools: Option<bool>,
    /// XP6: the other projects it also works in, each its own copy.
    #[serde(default)]
    also: Vec<crate::copies::Also>,
    /// PL5: the agent's own options (model, mode, others) before Noon's.
    #[serde(default)]
    agent_options: Vec<String>,
    /// AT1: the files sent for it (`attachment.put`), all of which must be here.
    #[serde(default)]
    pub(super) attachments: Vec<crate::attachments::Attachment>,
}

impl Start {
    /// What is wrong with the request itself, whatever runs now: also asked when
    /// a task is made to wait (`session.after.create`), so a bad one is refused
    /// there and not when its turn comes.
    pub(super) fn check(&self) -> Result<()> {
        if let Some(scope) = &self.requested_scope {
            scope.validate(&self.project_id)?;
        }
        if let Some(context) = &self.requested_context {
            context.validate(&self.project_id)?;
        }
        protocol::nonempty(
            &self.title,
            "task instructions",
            protocol::INSTRUCTIONS_LIMIT,
        )?;
        protocol::nonempty(&self.provider, "provider", 128)?;
        if self.args.len() > 128 || self.args.iter().any(|s| s.contains('\0') || s.len() > 8192) {
            bail!("invalid command arguments");
        }
        // PL5: only for the agents Noon starts itself, and never an option Noon sets.
        if !self.agent_options.is_empty() {
            if self.integration.is_none() {
                bail!("Agent options are for Claude Code and Codex; a command takes its own arguments");
            }
            crate::agent_options::validate(&self.agent_options, &self.provider)?;
        }
        if !self.attachments.is_empty() && self.integration.is_none() {
            bail!("Attachments are for Claude Code and Codex");
        }
        crate::attachments::validate(&self.attachments)?;
        Ok(())
    }
}

impl Server {
    /// SK2b: 45 s for the checkout once its lock is held; a task still waiting its
    /// turn behind other checkouts has the queue's limit (moved out of the control
    /// loop for OG1).
    pub(super) fn time_out_preparations(&mut self) -> Result<()> {
        let timed_out: Vec<_> = self
            .runners
            .iter()
            .filter(|(_, r)| {
                r.preparing
                    && r.since.elapsed()
                        > if r.locked {
                            Duration::from_secs(45)
                        } else {
                            crate::repository_identity::PREPARATION_QUEUE_LIMIT
                        }
            })
            .map(|(id, r)| (id.clone(), r.locked))
            .collect();
        for (id, locked) in timed_out {
            self.preparation_failed(
                &id,
                if locked {
                    "Workspace preparation exceeded 45 seconds. Any created checkout is retained."
                } else {
                    "Workspace preparation waited more than 10 minutes for the project's lock (other tasks' workspaces, a merge or a cleanup). Any created checkout is retained."
                }
                .into(),
            )?;
        }
        Ok(())
    }

    pub(super) fn start(&mut self, value: Value) -> Result<Value> {
        let began = Instant::now();
        let p: Start = serde_json::from_value(value)?;
        self.db.require_visible_project(&p.project_id)?;
        let id = crate::ids::Uuid::parse_str(&p.id)?.to_string();
        if let Some(scope) = &p.requested_scope {
            scope.validate(&p.project_id)?;
        }
        if let Some(context) = &p.requested_context {
            context.validate(&p.project_id)?;
        }
        let effective_prompt = if p.integration.is_some() {
            crate::task_context::effective_prompt(
                &p.title,
                p.requested_scope.as_ref(),
                p.requested_context.as_ref(),
            )?
        } else {
            None
        };
        if self.db.has_session(&id)? {
            let existing = self.db.session(&id)?;
            if existing.project_id != p.project_id
                || existing.title != p.title
                || existing.program != p.program
                || existing.args != p.args
                || existing.provider != p.provider
                || existing.draft_id != p.draft_id
                || existing.integration != p.integration
                || existing.requested_scope != p.requested_scope
                || existing.requested_context != p.requested_context
                || existing.effective_prompt != effective_prompt
                || existing.agent_tools != (p.agent_tools == Some(false)).then_some(false)
                || existing.agent_options != p.agent_options
                || existing.attachments != p.attachments
                || crate::copies::is_copy(&existing)
                || !self.same_copies(&id, &p.also)?
            {
                bail!("session id already belongs to a different launch");
            }
            return Ok(serde_json::to_value(existing)?);
        }
        if self.running_tasks() >= MAX_RUNNING {
            bail!("{RUNNING_LIMIT}");
        }
        p.check()?;
        self.attachments_arrived(&id, &p.attachments)?;
        if let Some(draft_id) = &p.draft_id {
            let (project, title): (String, String) = self
                .db
                .0
                .query_row(
                    "SELECT project_id,title FROM drafts WHERE id=?1",
                    [draft_id],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .context("Task draft no longer exists")?;
            if project != p.project_id
                || title != p.title
                || self.db.draft_scope(draft_id)? != p.requested_scope
                || self.db.draft_context(draft_id)? != p.requested_context
            {
                bail!("Task draft does not match this launch");
            }
            if self.db.sessions()?.iter().any(|s| {
                s.draft_id.as_ref() == Some(draft_id)
                    && !matches!(s.state.as_str(), "failed" | "interrupted")
            }) {
                bail!("This draft already has a task; open it from the Tasks list");
            }
        } else if let Some(context) = &p.requested_context {
            // Without a saved draft, a capture must match the map it was taken from.
            let publication = self
                .architecture
                .publication(&p.project_id, &context.publication_id)
                .map_err(|_| anyhow::anyhow!("The map these systems were selected on is no longer current; select them again"))?;
            context.matches(&publication)?;
        }
        let program = Path::new(&p.program);
        if !program.is_absolute() || !executable(program) {
            bail!(
                "Couldn’t start {} at {}. Click Rescan or choose an installed executable using its absolute path.",
                p.provider,
                program.display()
            );
        }
        let identity = crate::repository_identity::load(&self.db.0, &p.project_id)?;
        // PL1: a repeated request returned above; this start is timed from here.
        let together = self.start_times.preparing();
        self.start_times.begin(&id, &p.provider, began, together);
        self.start_times.mark(&id, start_timing::Phase::Checks);
        // Validate the entire launch before invoking the selected executable,
        // even for a read-only capability probe (with the login environment
        // read first, RG1, so the probe's deadline doesn't run meanwhile).
        crate::login_env::environment();
        self.start_times
            .mark(&id, start_timing::Phase::LoginEnvironment);
        if let Some(integration) = &p.integration {
            match integration.as_str() {
                "claude_hooks" if p.provider == "Claude Code" && p.args.is_empty() => {}
                "codex_hooks"
                    if p.provider == "Codex"
                        && p.args.is_empty()
                        && crate::codex::supported_checked(Path::new(&p.program), || {
                            identity.validate_directories().is_ok()
                        }) => {}
                "codex_terminal"
                    if p.provider == "Codex"
                        && p.args.is_empty()
                        && crate::codex::terminal_supported_checked(
                            Path::new(&p.program),
                            || identity.validate_directories().is_ok(),
                        ) => {}
                _ => bail!(
                    "Prompt submission/observation requires a supported matching provider with default arguments"
                ),
            }
        }
        self.start_times.mark(&id, start_timing::Phase::AgentCheck);
        identity.validate()?;
        let workspace = self.dir.join("workspaces").join(&id);
        let session = Session {
            id: id.clone(),
            project_id: p.project_id,
            title: p.title,
            provider: p.provider,
            program: p.program,
            args: p.args,
            workspace: workspace.to_string_lossy().into_owned(),
            branch: format!("atlas/{id}"),
            state: "preparing".into(),
            created_at: protocol::now(),
            exit_code: None,
            error: None,
            attention: false,
            archived: false,
            base_commit: None,
            draft_id: p.draft_id,
            agent_state: p
                .integration
                .as_deref()
                .filter(|mode| *mode != "codex_terminal")
                .map(|_| "connecting".into()),
            integration: p.integration,
            requested_scope: p.requested_scope,
            requested_context: p.requested_context,
            effective_prompt,
            resumes: 0,
            // Stored only when off, so a default launch's record is as before.
            agent_tools: (p.agent_tools == Some(false)).then_some(false),
            copy_of: None,
            agent_options: p.agent_options,
            attachments: p.attachments,
            agent_title: None,
            agent_title_source: None,
            agent_model: None,
            agent_effort: None,
            agent_choice_at: None,
            user_title: None,
            ended_at: None,
            push_target: None,
        };
        if serde_json::to_vec(&session)?.len() > crate::database::SESSION_START_LIMIT {
            bail!("These task instructions are too large to store; shorten them");
        }
        // XP6: every other project validated before anything is saved.
        let copies = self.copy_records(&session, &p.also)?;
        // Durable intent precedes any filesystem or process side effect: the
        // task and its copies in one transaction.
        if copies.is_empty() {
            self.db.save_session(&session)?;
        } else {
            let records: Vec<Session> = copies.iter().map(|(copy, _)| copy.clone()).collect();
            crate::copies::save_intent(&self.db, &session, &records)?;
        }
        let prepared = self
            .deliver_attachments(&session)
            .and_then(|()| self.prepare(&session, &identity));
        match prepared {
            Ok(runner) => {
                self.left_after_stop.remove(&id);
                self.runners.insert(id.clone(), runner);
                self.await_copies(&id, copies);
            }
            Err(error) => {
                // The runtime's stderr is the app's log (RG3); never instructions.
                diag!("session {id}: couldn't start: {error:#}");
                let mut failed = session.clone();
                failed.state = "failed".into();
                failed.error = Some(format!("{error:#}"));
                failed.attention = true;
                self.db.save_session(&failed)?;
                return Err(error);
            }
        }
        Ok(serde_json::to_value(session)?)
    }
    pub(super) fn prepare(
        &self,
        session: &Session,
        identity: &crate::repository_identity::Repository,
    ) -> Result<Runner> {
        identity.validate()?;
        let owner = iso_code::restricted::OwnerIntent::capture(
            &session.id,
            &session.project_id,
            &self.dir,
            identity.root(),
            identity.common(),
        )?;
        identity.validate()?;
        let mut command = Command::new(std::env::current_exe()?);
        command
            .arg("workspace-create")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .process_group(0);
        workspace::clean_git(&mut command);
        let mut child = crate::descriptors::spawn(&mut command)?;
        let mut input = child.stdin.take().unwrap();
        let held = self.launches_first(identity.common());
        let result = writeln!(
            input,
            "{}",
            json!({"repo":identity.root(),"workspace":session.workspace,"branch":session.branch,"repository_identity":identity,"atlas_owner_intent":owner,"hold":held})
        );
        let mut stderr = child.stderr.take().unwrap();
        let stdout = child.stdout.take().unwrap();
        let tx = self.tx.clone();
        let id = session.id.clone();
        // The worker's first line says it holds the operation lock (its checkout
        // starts); the rest is the workspace identity.
        let locked_tx = self.tx.clone();
        let locked_id = id.clone();
        let reader = std::thread::spawn(move || -> Result<Vec<u8>> {
            let mut stdout = BufReader::new(stdout.take(16384 + 64));
            let mut first = Vec::new();
            std::io::BufRead::read_until(&mut stdout, b'\n', &mut first)?;
            // SK2b: it waits its turn first when other work holds the lock.
            if first == WORKSPACE_WAITING.as_bytes() {
                let _ = locked_tx.send(Message::WorkspaceWaiting(locked_id.clone()));
                first.clear();
                std::io::BufRead::read_until(&mut stdout, b'\n', &mut first)?;
            }
            if first == WORKSPACE_LOCKED.as_bytes() {
                let _ = locked_tx.send(Message::WorkspaceLocked(locked_id));
                first.clear();
            }
            stdout.read_to_end(&mut first)?;
            Ok(first)
        });
        // The worker's stderr closes only on exit. Drain continuously, retain a bounded diagnostic.
        std::thread::spawn(move || {
            let mut error = Vec::new();
            let mut buffer = [0; 4096];
            while let Ok(n) = stderr.read(&mut buffer) {
                if n == 0 {
                    break;
                }
                if error.len() < 8192 {
                    error.extend_from_slice(&buffer[..n.min(8192 - error.len())]);
                }
            }
            let output = reader.join();
            let result = if error.is_empty() {
                (|| {
                    let bytes =
                        output.map_err(|_| anyhow::anyhow!("Workspace output reader failed"))??;
                    if bytes.len() > 16384 {
                        bail!("Workspace identity exceeds its size limit");
                    }
                    let result: Value = serde_json::from_slice(&bytes)?;
                    Ok(serde_json::from_value(result["worktree_identity"].clone())?)
                })()
            } else {
                // The worker prints `atlas-runtime: <error>`; the task shows the error.
                let text = String::from_utf8_lossy(&error);
                let text = text.trim();
                Err(anyhow::anyhow!(
                    "{}",
                    text.strip_prefix("atlas-runtime: ").unwrap_or(text)
                ))
            };
            let _ = tx.send(Message::Workspace(id, result));
        });
        let runner = Runner {
            child,
            input: None,
            worker: Some(input),
            held,
            preparing: true,
            locked: false,
            waiting: false,
            generation: 0,
            resumes: 0,
            since: Instant::now(),
            repository_identity: identity.clone(),
            owner_intent: owner,
        };
        result?;
        Ok(runner)
    }
    /// A worker's workspace proven (its identity, its lock, its owner record) and
    /// saved with its baseline and identity binding, ready for an agent.
    pub(super) fn prove_prepared(
        &mut self,
        id: &str,
        identity: &crate::repository_identity::Repository,
        worktree: &crate::repository_identity::Worktree,
        owner_intent: &iso_code::restricted::OwnerIntent,
    ) -> Result<(Session, iso_code::restricted::OwnerRecord)> {
        let mut session = self.db.session(id)?;
        // PL2: `validate_locked` below checks the repository first.
        if !worktree.agrees(
            Path::new(&session.workspace),
            &format!("refs/heads/{}", session.branch),
        ) {
            bail!("Worker identity contradicts session workspace");
        }
        worktree.validate_locked(identity)?;
        self.deliver_attachments(&session)?;
        let owner_record = iso_code::restricted::created_owner(owner_intent)?;
        session.base_commit = Some(owner_record.base_commit.clone());
        self.db.save_prepared_session(&session, worktree)?;
        Ok((session, owner_record))
    }
    pub(super) fn launch(
        &mut self,
        id: &str,
        identity: crate::repository_identity::Repository,
        worktree: crate::repository_identity::Worktree,
        owner_intent: iso_code::restricted::OwnerIntent,
    ) -> Result<()> {
        let (session, owner_record) =
            self.prove_prepared(id, &identity, &worktree, &owner_intent)?;
        self.start_times.mark(id, start_timing::Phase::Baseline);
        self.supervise(
            &session,
            identity,
            worktree,
            owner_intent,
            owner_record,
            false,
        )
    }
    /// Starts an ended Claude Code or Codex task's agent again in its retained
    /// workspace, continuing its conversation (`claude --resume`, `codex resume
    /// --last` in the task's own folder). The same task, branch and history; its
    /// workspace must still be the one Atlas created and still own.
    pub(super) fn resume(&mut self, value: Value) -> Result<Value> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Resume {
            id: String,
        }
        let p: Resume = serde_json::from_value(value)?;
        let id = crate::ids::Uuid::parse_str(&p.id)?.to_string();
        self.refuse_copy(&id)?;
        let mut session = self.db.session(&id)?;
        if self.runners.contains_key(&id) || session.state == "running" {
            // A repeated request after a late reply: the agent is already back.
            if self.runners.contains_key(&id) && session.state == "running" {
                return Ok(serde_json::to_value(session)?);
            }
            bail!("This task is still running");
        }
        if !matches!(session.state.as_str(), "stopped" | "exited" | "interrupted") {
            bail!("Only a stopped or interrupted task can be resumed");
        }
        if session.archived {
            bail!("This task was removed");
        }
        if self.discard_pending(&id)? {
            bail!("This task is being removed");
        }
        self.db.require_visible_project(&session.project_id)?;
        let supported = match session.integration.as_deref() {
            Some("claude_hooks") => session.provider == "Claude Code",
            Some("codex_hooks" | "codex_terminal") => session.provider == "Codex",
            _ => false,
        };
        if !supported || !session.args.is_empty() {
            bail!("Only Claude Code and Codex tasks can be resumed");
        }
        let Some(base_commit) = session.base_commit.clone() else {
            bail!("This task's workspace was never created; start a new task");
        };
        if self.running_tasks() >= MAX_RUNNING {
            bail!("{RUNNING_LIMIT}");
        }
        if self.merging
            || self.git_writing(&id)
            || self.reconciling.values().any(|pending| pending == &id)
        {
            bail!("A merge or workspace operation is in progress; resume after it finishes");
        }
        let cleanup = crate::workspace_cleanup_journal::status(&self.db.0, &id)?;
        if !matches!(cleanup["kind"].as_str(), Some("not_requested" | "retained")) {
            bail!("This task's workspace was cleaned up or has a cleanup pending; it can't be resumed");
        }
        let program = Path::new(&session.program);
        if !program.is_absolute() || !executable(program) {
            bail!(
                "{} is no longer installed at {}; start a new task",
                session.provider,
                session.program
            );
        }
        let identity = crate::repository_identity::load(&self.db.0, &session.project_id)?;
        crate::login_env::environment();
        match session.integration.as_deref() {
            Some("codex_hooks") | Some("codex_terminal")
                if !crate::codex::terminal_supported_checked(program, || {
                    identity.validate_directories().is_ok()
                }) =>
            {
                bail!("This version of Codex can't be resumed by Noon; update Codex and try again")
            }
            _ => {}
        }
        identity.validate()?;
        let worktree = crate::workspace_lifecycle::binding(&self.db.0, &id)?
            .context("This task's workspace identity wasn't recorded; start a new task")?;
        if !worktree.agrees(
            Path::new(&session.workspace),
            &format!("refs/heads/{}", session.branch),
        ) {
            bail!("Workspace identity contradicts the task; workspace retained");
        }
        worktree.validate_locked(&identity)?;
        let owner_intent = iso_code::restricted::OwnerIntent::capture(
            &id,
            &session.project_id,
            &self.dir,
            identity.root(),
            identity.common(),
        )?;
        let owner_record = iso_code::restricted::created_owner(&owner_intent)?;
        if owner_record.base_commit != base_commit {
            bail!("Workspace ownership contradicts the task; workspace retained");
        }
        // XP7: each copy still there passes the same checks, or nothing changes.
        self.check_copies_for_resume(&id)?;
        // The old agent may have left the terminal in a full-screen or special
        // mode when it ended; reset those before its resumed output.
        self.rings
            .seal(&self.db.0, &id, RESUME_MARKER.as_bytes().to_vec())?;
        session.state = "running".into();
        self.live.start(
            &id,
            &session.project_id,
            PathBuf::from(&session.workspace),
            Instant::now(),
            crate::protocol::now(),
        );
        session.exit_code = None;
        session.error = None;
        session.attention = false;
        session.agent_state =
            (session.integration.as_deref() != Some("codex_terminal")).then(|| "connecting".into());
        session.resumes = session.resumes.saturating_add(1);
        self.db.save_resumed_session(&session)?;
        self.copies_live(&id, true)?;
        if let Err(error) = self.supervise(
            &session,
            identity,
            worktree,
            owner_intent,
            owner_record,
            true,
        ) {
            // Never left registered as running because a write failed.
            let _ = self.flush_output(&id);
            self.runners.remove(&id);
            // Interrupted, not failed, so Resume can be tried again.
            diag!("session {id}: couldn't resume: {error:#}");
            let mut ended = self.db.session(&id)?;
            ended.state = "interrupted".into();
            ended.agent_state = None;
            ended.error = Some(format!(
                "Couldn't resume the agent: {error:#}. Workspace retained."
            ));
            ended.attention = true;
            self.db.save_session(&ended)?;
            return Err(error);
        }
        diag!("session {id}: resumed ({})", session.provider);
        Ok(serde_json::to_value(session)?)
    }
}
