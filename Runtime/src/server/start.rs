//! `session.start`: validating a launch, saving its intent, preparing its
//! workspace and launching its agent (moved out of server.rs whole for XP6).
use super::*;

impl Server {
    pub(super) fn start(&mut self, value: Value) -> Result<Value> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Start {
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
        }
        let p: Start = serde_json::from_value(value)?;
        self.db.require_visible_project(&p.project_id)?;
        let id = uuid::Uuid::parse_str(&p.id)?.to_string();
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
        let exists: bool = self.db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM sessions WHERE id=?1)",
            [&id],
            |r| r.get(0),
        )?;
        if exists {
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
            {
                bail!("session id already belongs to a different launch");
            }
            return Ok(serde_json::to_value(existing)?);
        }
        if self.runners.len() >= MAX_RUNNING {
            bail!("{RUNNING_LIMIT}");
        }
        protocol::nonempty(&p.title, "task instructions", protocol::INSTRUCTIONS_LIMIT)?;
        protocol::nonempty(&p.provider, "provider", 128)?;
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
        if p.args.len() > 128 || p.args.iter().any(|s| s.contains('\0') || s.len() > 8192) {
            bail!("invalid command arguments");
        }
        let program = Path::new(&p.program);
        if !program.is_absolute() || !executable(program) {
            bail!("choose an installed executable using its absolute path");
        }
        let identity = crate::repository_identity::load(&self.db.0, &p.project_id)?;
        // Validate the entire launch before invoking the selected executable,
        // even for a read-only capability probe (with the login environment
        // read first, RG1, so the probe's deadline doesn't run meanwhile).
        crate::login_env::environment();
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
        };
        if serde_json::to_vec(&session)?.len() > crate::database::SESSION_START_LIMIT {
            bail!("These task instructions are too large to store; shorten them");
        }
        // Durable intent precedes any filesystem or process side effect.
        self.db.save_session(&session)?;
        match self.prepare(&session, &identity) {
            Ok(runner) => {
                self.runners.insert(id, runner);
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
        let mut child = command.spawn()?;
        let mut input = child.stdin.take().unwrap();
        let result = writeln!(
            input,
            "{}",
            json!({"repo":identity.root(),"workspace":session.workspace,"branch":session.branch,"repository_identity":identity,"atlas_owner_intent":owner})
        );
        drop(input);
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
            preparing: true,
            locked: false,
            waiting: false,
            generation: 0,
            since: Instant::now(),
            repository_identity: identity.clone(),
            owner_intent: owner,
        };
        result?;
        Ok(runner)
    }
    pub(super) fn launch(
        &mut self,
        id: &str,
        identity: crate::repository_identity::Repository,
        worktree: crate::repository_identity::Worktree,
        owner_intent: iso_code::restricted::OwnerIntent,
    ) -> Result<()> {
        let mut session = self.db.session(id)?;
        identity.validate()?;
        if !worktree.agrees(
            Path::new(&session.workspace),
            &format!("refs/heads/{}", session.branch),
        ) {
            bail!("Worker identity contradicts session workspace");
        }
        worktree.validate_locked(&identity)?;
        let owner_record = iso_code::restricted::created_owner(&owner_intent)?;
        session.base_commit = Some(owner_record.base_commit.clone());
        self.db.save_prepared_session(&session, &worktree)?;
        self.supervise(
            &session,
            identity,
            worktree,
            owner_intent,
            owner_record,
            false,
        )
    }
}
