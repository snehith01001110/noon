use crate::{
    database::{Database, Session},
    graph,
    protocol::{self, Request, Response},
    review,
    supervisor::{Control, Event},
    workspace,
};
use anyhow::{bail, Context, Result};
use base64::Engine;
use rusqlite::{params, OptionalExtension};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    fs::{File, OpenOptions},
    io::{BufReader, Read, Write},
    os::unix::{fs::PermissionsExt, io::AsRawFd, process::CommandExt},
    path::{Path, PathBuf},
    process::{Child, ChildStdin, Command, Stdio},
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc, Arc,
    },
    time::{Duration, Instant},
};

/// Written into a resumed task's terminal history before its agent starts again:
/// leave the alternate screen, reset modes the ended agent may have left on
/// (mouse reporting, bracketed paste, focus events, hidden cursor), then a line.
const RESUME_MARKER: &str = "\x1b[?1049l\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[?1004l\x1b[?2004l\x1b[<u\x1b[!p\x1b[?25h\x1b[0m\r\n\x1b[2m\u{2500}\u{2500} Resumed \u{2500}\u{2500}\x1b[0m\r\n";

static TERMINATING: AtomicBool = AtomicBool::new(false);
/// Numbers each terminal supervisor, so a message from an ended one (still
/// exiting while its task is resumed) never reaches the new one.
static SUPERVISOR_GENERATION: AtomicU64 = AtomicU64::new(1);
extern "C" fn terminate(_: i32) {
    TERMINATING.store(true, Ordering::SeqCst);
}

enum Message {
    Request(Request),
    Invalid(String),
    Workspace(String, Result<crate::repository_identity::Worktree>),
    /// The workspace creator holds the project's operation lock: its checkout
    /// starts now, and the preparation deadline counts from here (PF1).
    WorkspaceLocked(String),
    /// SK2b: the creator waits its turn for the lock (other work holds it).
    WorkspaceWaiting(String),
    /// From the supervisor of this generation.
    Session(String, u64, Event),
    Lost(String, u64),
    Inspection(u64, Response),
    /// The merge worker (an attempt or startup recovery) finished.
    Merged,
    /// An architecture analysis worker finished and its output was verified.
    Architecture(crate::architecture::jobs::Completion),
    /// A line from the code graph's indexer child, or its end (LM2).
    Codegraph(crate::codegraph::indexer::Event),
    /// A task's Git write (GP1) finished: its session and reply.
    GitWrite(String, Response),
    /// A save (ED0) finished: its key and reply.
    FileWrite(String, Response),
    /// A save is about to give a task's file its new content: the task's
    /// supervisor is told it is the user's (session, file id, until in ms
    /// since the epoch), then the save goes on.
    OwnWrite(String, String, i64, mpsc::SyncSender<()>),
    /// A project's repository operation (GP3): `operate`'s reply once its
    /// checks are done (Some), or the operation ended (None).
    Repository(String, Option<Response>),
}
/// A project's running or last repository operation (GP3).
struct RepositoryOperation {
    record: Arc<std::sync::Mutex<crate::git_panel::Record>>,
    cancel: Arc<AtomicBool>,
    /// Some while it runs.
    thread: Option<std::thread::JoinHandle<()>>,
}
/// What a `files.*` request reads or writes: a task's workspace or a
/// project's checkout.
#[derive(Clone, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum FilesRoot {
    Session(String),
    Project(String),
}
/// A save running on a worker of its own (ED0, `files.write`).
struct FileWrite {
    cancel: Arc<AtomicBool>,
    thread: std::thread::JoinHandle<()>,
    /// The project it writes in, and the task when in a task's workspace.
    project: String,
    session: Option<String>,
}
/// Saves at once, over every root; more are `busy`.
const FILE_WRITES: usize = 16;
/// Why a task's agent rules out the user's own writes in its workspace (Git
/// writes, GP1, and saves, ED0); None when it doesn't. A task without
/// provider states (a terminal-only agent) never reports working.
fn agent_working(session: &Session) -> Option<&'static str> {
    match session.state.as_str() {
        "preparing" => Some("The task's workspace is still being prepared"),
        "stopping" => Some("The task is stopping; try again when it has stopped"),
        "running"
            if matches!(
                session.agent_state.as_deref(),
                Some("working" | "background")
            ) =>
        {
            Some("The agent is working; wait until it finishes its turn, or stop the task")
        }
        _ => None,
    }
}
/// A Git write running in a task's workspace (GP1).
struct GitWrite {
    cancel: Arc<AtomicBool>,
    thread: std::thread::JoinHandle<()>,
}
struct Runner {
    child: Child,
    input: Option<mpsc::SyncSender<Control>>,
    preparing: bool,
    /// SK2b: the workspace creator holds the project's lock (its checkout
    /// runs); until then it waits its turn, under the queue's limit.
    locked: bool,
    /// SK2b: the creator found the lock held by other work and waits for it.
    waiting: bool,
    /// The supervisor's generation; 0 while the workspace is being created.
    generation: u64,
    since: Instant,
    repository_identity: crate::repository_identity::Repository,
    owner_intent: iso_code::restricted::OwnerIntent,
}
impl Drop for Runner {
    fn drop(&mut self) {
        if self.preparing {
            // Unreaped worker in its own process group; no persisted PID is used.
            unsafe {
                libc::kill(-(self.child.id() as i32), libc::SIGKILL);
            }
        } else {
            // Closing the control pipe tells the independent PTY owner to terminate its child.
            self.input.take();
        }
        // PTY supervisors have a 750ms escalation and bounded output drain.
        let deadline = Instant::now() + Duration::from_secs(3);
        loop {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                break;
            }
            if Instant::now() >= deadline {
                let _ = self.child.kill();
                let _ = self.child.wait();
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}
/// Tasks preparing or running at once (PF1): 20 measured smoothly with the
/// app's request pattern (`scripts/measure_load.py`); a project can hold 20
/// workspaces in any case.
const MAX_RUNNING: usize = 20;
/// The workspace creator's first line once it holds the operation lock.
pub const WORKSPACE_LOCKED: &str = "{\"locked\":true}\n";
/// SK2b: the creator's line when the lock is held by other work (another
/// task's checkout, a merge, a cleanup), before it waits its turn.
pub const WORKSPACE_WAITING: &str = "{\"waiting\":true}\n";
const RUNNING_LIMIT: &str =
    "Noon runs at most 20 tasks at once. Stop or finish a task, then start this one.";

struct Server {
    db: Database,
    reconciliation_database:
        std::result::Result<crate::workspace_reconciliation::DatabaseFiles, String>,
    dir: PathBuf,
    runners: HashMap<String, Runner>,
    /// Ended tasks' runners being dropped off the control loop (`reap`).
    reaping: Vec<std::thread::JoinHandle<()>>,
    tx: mpsc::SyncSender<Message>,
    inspections: HashMap<u64, crate::inspection::Job>,
    next_inspection: u64,
    /// Exact stopped Session reservations for explicit retained recovery.
    reconciling: HashMap<u64, String>,
    graph_index: Arc<crate::graph_index::GraphIndex>,
    /// One merge attempt or recovery at a time, off the control loop.
    merging: bool,
    /// Stage, discard or commit in a task's workspace, one per task (GP1).
    git_writes: HashMap<String, GitWrite>,
    /// Saves (ED0), one per root and path (ASCII case ignored).
    file_writes: HashMap<String, FileWrite>,
    /// Fetch, pull, push or switch in a project's checkout, one per project
    /// at a time; the last one stays for `project.repository.operation` (GP3).
    repository_operations: HashMap<String, RepositoryOperation>,
    /// When shutdown stops waiting for Git writes and repository operations.
    stop_deadline: Option<Instant>,
    /// Architecture analysis workers (SM04); unadvertised until SM05.
    architecture: crate::architecture::jobs::Jobs,
    codegraph: crate::codegraph::indexer::Indexer,
    /// LM4: each task's worktree changes the code graph hasn't seen.
    live: crate::coordination::triggers::LiveSet,
    /// AG-R3: which terminal tasks look busy (a write while printing).
    busy: crate::busy::Busy,
    /// CO3: merge forecasts, and the coordination revision each project was
    /// last ordered at, with when (and when the projects were last looked at).
    forecasts: crate::coordination::forecast::Forecasts,
    forecasted: HashMap<String, (u64, Instant)>,
    forecast_check: Option<Instant>,
    /// Terminal output not yet stored, per session, with when it began
    /// (see `OUTPUT_BATCH_DELAY`).
    pending_output: HashMap<String, (Vec<u8>, Instant)>,
}
/// How long terminal output may wait to be stored with what follows it. A
/// busy agent's many small redraws become a few writes a second, so several
/// agents can stream at once while typing is handled at once.
const OUTPUT_BATCH_DELAY: Duration = Duration::from_millis(40);
/// Stored at once beyond this much.
const OUTPUT_BATCH_BYTES: usize = 64 * 1024;
impl Server {
    fn handle(&mut self, request: &Request) -> Result<Value> {
        // Reads see every byte received. Requests that change or remove tasks
        // see it stored first; frequent controls don't wait for it.
        match request.method.as_str() {
            "session.output" => {
                if let Some(id) = request.params["id"].as_str() {
                    self.flush_output(id)?;
                }
            }
            "hello"
            | "snapshot"
            | "activity.read"
            | "session.input"
            | "session.resize"
            | "session.interrupt"
            | "session.integration.status"
            | "project.repository.operation"
            | "project.repository.cancel" => {}
            _ => self.flush_all_output()?,
        }
        if request.version != protocol::VERSION {
            bail!(
                "unsupported protocol version {}; expected 1",
                request.version
            );
        }
        protocol::nonempty(&request.id, "request id", 128)?;
        match request.method.as_str() {
            "hello" => Ok(
                json!({"protocol_version":1,"runtime_version":env!("CARGO_PKG_VERSION"),"capabilities":["isolated_workspaces","pty","resize","interrupt","durable_sessions","crash_recovery","workspace_review","project_graph","project_graph_generations","project_graph_configuration","project_graph_declared_roles_v1","project_graph_scope_coverage_v1","activity_stream_v1","claude_activity_v1","git_activity_v1","integration_preflight_v1","integration_merge_v1","workspace_inspection_v1","workspace_reconciliation_v1","workspace_legacy_adoption_v1","workspace_incomplete_annotation_v1","workspace_cleanup_preview_v1","workspace_cleanup_v1","workspace_cleanup_v2","workspace_cleanup_finish_v1","session_delete_v1","atlas_erase_v1","architecture_map_v1","architecture_settings_v1","architecture_cancel_v1","architecture_runs_v1","tools_check_v1","session_resume_v1","files_v1","files_find_v1","architecture_files_v1","whole_map_v1","whole_map_live_v1","whole_map_live_edges_v1","whole_map_edge_summary_v1","map_communities_v1","map_file_edges_v1","coordination_v1","coordination_forecast_v1","session_footprint_v1","map_symbols_v1","session_symbols_v1","workspace_commit_v1","frames_v2","files_write_v1","files_highlight_v1",crate::git_panel::PANEL_CAPABILITY,crate::git_panel::OPERATIONS_CAPABILITY,crate::git_panel::OPERATIONS_V2_CAPABILITY,crate::task_context::CAPABILITY],"max_sessions":MAX_RUNNING}),
            ),
            "snapshot" => {
                let mut snapshot = self.db.snapshot()?;
                // AG-R3: the terminal tasks that look busy, as of this reply.
                let busy = self.busy.sessions(
                    snapshot["sessions"]
                        .as_array()
                        .map_or(&[][..], Vec::as_slice),
                    Instant::now(),
                );
                snapshot["busy"] = json!(busy);
                // SK2b: the tasks whose workspace waits its turn for the
                // project's lock, behind other tasks' checkouts.
                let queued: Vec<&String> = self
                    .runners
                    .iter()
                    .filter(|(_, r)| r.preparing && r.waiting && !r.locked)
                    .map(|(id, _)| id)
                    .collect();
                snapshot["queued"] = json!(queued);
                Ok(snapshot)
            }
            "activity.read" => {
                let mut reply = crate::activity::read(
                    &self.db,
                    serde_json::from_value(request.params.clone())?,
                )?;
                // Architecture job status rides along so the app reads a map only when
                // it changed (SM13.1).
                reply["architecture"] = self.architecture.statuses();
                // LM2: the code graph's base, per followed project.
                reply["codegraph"] = self.codegraph.statuses();
                // CO1: what each project's live tasks share.
                let mut coordination = self.codegraph.coordination();
                // CO5 review: a finished forecast moves `forecasts`, so the
                // app reads again though no overlay changed.
                for (project, serial) in self.forecasts.serials() {
                    if let Some(entry) = coordination.get_mut(&project) {
                        entry["forecasts"] = serial.into();
                    }
                }
                reply["coordination"] = coordination;
                Ok(reply)
            }
            "providers" => {
                crate::login_env::environment();
                Ok(json!(providers()))
            }
            "tools.check" => Ok(tools_check()),
            "project.architecture.refresh" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Refresh {
                    id: String,
                    /// P0.8: the app's own refresh, which leaves a cancelled map alone.
                    #[serde(default)]
                    automatic: bool,
                }
                let p: Refresh = serde_json::from_value(request.params.clone())?;
                // A removed project is never mapped again until it is re-added.
                self.db.require_visible_project(&p.id)?;
                let name: String =
                    self.db
                        .0
                        .query_row("SELECT name FROM projects WHERE id=?1", [&p.id], |r| {
                            r.get(0)
                        })?;
                // Decode only; the worker validates the identity before using Git.
                let identity = crate::repository_identity::load_record(&self.db.0, &p.id)?;
                self.architecture.refresh(
                    crate::architecture::jobs::Target {
                        project_id: p.id,
                        name,
                        identity,
                    },
                    p.automatic,
                )
            }
            // P0.9: how the project's map runs ended, newest first.
            "project.architecture.runs" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Runs {
                    id: String,
                }
                let p: Runs = serde_json::from_value(request.params.clone())?;
                self.known_project(&p.id)?;
                Ok(
                    json!({"runs": crate::architecture::jobs::runs(self.architecture.data(), &p.id)}),
                )
            }
            // P0.8: stops a project's map run, or takes it out of the queue.
            "project.architecture.cancel" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Cancel {
                    id: String,
                }
                let p: Cancel = serde_json::from_value(request.params.clone())?;
                self.known_project(&p.id)?;
                self.architecture.cancel(&p.id)
            }
            // Compatibility with the former per-project reading toggle.
            "project.architecture.settings" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Settings {
                    id: String,
                    #[serde(default)]
                    read_everything: Option<bool>,
                }
                let p: Settings = serde_json::from_value(request.params.clone())?;
                self.known_project(&p.id)?;
                match p.read_everything {
                    Some(enabled) => {
                        let root: String = self.db.0.query_row(
                            "SELECT path FROM projects WHERE id=?1",
                            [&p.id],
                            |r| r.get(0),
                        )?;
                        self.architecture.set_read_everything(
                            &p.id,
                            std::path::Path::new(&root),
                            enabled,
                        )
                    }
                    None => Ok(crate::architecture::jobs::settings_reply(
                        self.architecture.data(),
                        &p.id,
                    )),
                }
            }
            "project.architecture.read" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Read {
                    id: String,
                }
                let p: Read = serde_json::from_value(request.params.clone())?;
                self.known_project(&p.id)?;
                Ok(self.architecture.read(&p.id))
            }
            "project.architecture.records" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Records {
                    id: String,
                    publication_id: String,
                    collection: String,
                    #[serde(default)]
                    cursor: Option<String>,
                }
                let p: Records = serde_json::from_value(request.params.clone())?;
                self.known_project(&p.id)?;
                let collection = crate::architecture::store::Collection::parse(&p.collection)
                    .ok_or_else(|| {
                        crate::architecture::store::MethodError::InvalidValue(
                            "unknown collection".into(),
                        )
                    })?;
                let publication = self.architecture.publication(&p.id, &p.publication_id)?;
                Ok(crate::architecture::store::records(
                    &publication,
                    collection,
                    p.cursor.as_deref(),
                )?)
            }
            "project.architecture.children" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Children {
                    id: String,
                    publication_id: String,
                    entity_id: String,
                    #[serde(default)]
                    context_id: Option<String>,
                    #[serde(default)]
                    cursor: Option<String>,
                    limit: usize,
                }
                let p: Children = serde_json::from_value(request.params.clone())?;
                self.known_project(&p.id)?;
                let publication = self.architecture.publication(&p.id, &p.publication_id)?;
                Ok(crate::architecture::store::children(
                    &publication,
                    &p.entity_id,
                    p.context_id.as_deref(),
                    p.cursor.as_deref(),
                    p.limit,
                )?)
            }
            "project.add" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Add {
                    path: String,
                }
                let p: Add = serde_json::from_value(request.params.clone())?;
                let (root, common) = workspace::identify(&p.path)?;
                let id = crate::repository_identity::register(
                    &self.db.0,
                    &root,
                    &common,
                    &self.db.sessions()?,
                )?;
                self.db.0.execute(
                    "DELETE FROM metadata WHERE key=?1",
                    [format!("removed_project:{id}")],
                )?;
                // SM27: a re-added folder keeps its map settings.
                Ok(json!({"id":id}))
            }
            "project.remove" => {
                let id = field(&request.params, "id")?;
                if self.repository_operating(id, false) {
                    bail!("A fetch, pull, push or switch is running in this project; remove it after it finishes");
                }
                for pending in self.reconciling.values() {
                    if self.db.session(pending)?.project_id == id {
                        bail!(
                            "Workspace operation in progress; remove the project after it finishes"
                        );
                    }
                }
                let repository = crate::repository_identity::load_record(&self.db.0, id).ok();
                self.db.remove_project(id)?;
                self.graph_index.remove(id);
                self.architecture.forget(id);
                self.codegraph.forget(id);
                self.forecasts.forget(id);
                self.forecasted.remove(id);
                // With no Atlas workspace left in the repository, Atlas's own
                // folder and lock leave its .git too (CL3). Best effort.
                if let Some(repository) = repository {
                    if !crate::workspace_cleanup_journal::cleanup_unfinished(&self.db.0, id)
                        .unwrap_or(true)
                    {
                        let _ =
                            crate::workspace_cleanup_journal::forget_repository(&repository, None);
                    }
                }
                Ok(json!({}))
            }
            "project.graph.configuration" => {
                let id = field(&request.params, "id")?;
                graph::bounded(
                    serde_json::to_value(crate::graph_config::Configuration::read(&self.db, id)?)?,
                    graph::OVERVIEW_BYTES,
                )
            }
            "project.graph.configure" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Configure {
                    id: String,
                    expected_revision: String,
                    edit: crate::graph_config::Edit,
                }
                let params: Configure = serde_json::from_value(request.params.clone())?;
                let (config, created_area_id) = crate::graph_config::Configuration::edit(
                    &self.db,
                    &params.id,
                    &params.expected_revision,
                    params.edit,
                )?;
                Ok(json!({"revision":config.revision,"created_area_id":created_area_id}))
            }
            "draft.save" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Draft {
                    id: String,
                    project_id: String,
                    title: String,
                    provider: String,
                    #[serde(default)]
                    requested_scope: Option<crate::task_scope::Scope>,
                    #[serde(default)]
                    requested_context: Option<crate::task_context::Context>,
                }
                let p: Draft = serde_json::from_value(request.params.clone())?;
                if let Some(context) = &p.requested_context {
                    context.validate(&p.project_id)?;
                }
                self.db.require_visible_project(&p.project_id)?;
                uuid::Uuid::parse_str(&p.id)?;
                protocol::nonempty(&p.title, "task instructions", protocol::INSTRUCTIONS_LIMIT)?;
                protocol::nonempty(&p.provider, "provider", 128)?;
                if let Some(scope) = &p.requested_scope {
                    scope.validate(&p.project_id)?;
                }
                let tx = self.db.0.unchecked_transaction()?;
                let existing: Option<(String, String, String)> = tx
                    .query_row(
                        "SELECT project_id,title,provider FROM drafts WHERE id=?1",
                        [&p.id],
                        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
                    )
                    .optional()?;
                if let Some((project, title, provider)) = existing {
                    if project != p.project_id
                        || title != p.title
                        || provider != p.provider
                        || self.db.draft_scope(&p.id)? != p.requested_scope
                        || self.db.draft_context(&p.id)? != p.requested_context
                    {
                        bail!("Task draft id already belongs to different instructions or scope");
                    }
                } else {
                    // A new capture must match the map it was taken from; a saved
                    // draft keeps it as captured.
                    if let Some(context) = &p.requested_context {
                        let publication = self
                            .architecture
                            .publication(&p.project_id, &context.publication_id)
                            .map_err(|_| anyhow::anyhow!("The map these systems were selected on is no longer current; select them again"))?;
                        context.matches(&publication)?;
                    }
                    tx.execute("INSERT INTO drafts(id,project_id,title,provider,created_at) VALUES(?1,?2,?3,?4,?5)", params![p.id,p.project_id,p.title,p.provider,protocol::now()])?;
                    if let Some(scope) = &p.requested_scope {
                        tx.execute(
                            "INSERT INTO metadata(key,value) VALUES(?1,?2)",
                            params![
                                format!("draft_scope:{}", p.id),
                                serde_json::to_string(scope)?
                            ],
                        )?;
                    }
                    if let Some(context) = &p.requested_context {
                        tx.execute(
                            "INSERT INTO metadata(key,value) VALUES(?1,?2)",
                            params![
                                format!("draft_context:{}", p.id),
                                serde_json::to_string(context)?
                            ],
                        )?;
                    }
                }
                tx.commit()?;
                Ok(json!({"id":p.id}))
            }
            "draft.remove" => {
                let id = field(&request.params, "id")?;
                let tx = self.db.0.unchecked_transaction()?;
                tx.execute("DELETE FROM drafts WHERE id=?1", [id])?;
                tx.execute(
                    "DELETE FROM metadata WHERE key=?1",
                    [format!("draft_scope:{id}")],
                )?;
                tx.execute(
                    "DELETE FROM metadata WHERE key=?1",
                    [format!("draft_context:{id}")],
                )?;
                tx.commit()?;
                Ok(json!({}))
            }
            "session.start" => self.start(request.params.clone()),
            "session.resume" => self.resume(request.params.clone()),
            "session.input" | "session.resize" | "session.interrupt" | "session.stop" => {
                let id = field(&request.params, "id")?;
                let runner = self
                    .runners
                    .get_mut(id)
                    .context("session has no running process")?;
                if runner.preparing {
                    if request.method != "session.stop" {
                        bail!("workspace is still preparing");
                    }
                    self.runners.remove(id);
                    let mut session = self.db.session(id)?;
                    session.state = "interrupted".into();
                    session.error = Some(
                        "Workspace preparation cancelled; any created checkout is retained.".into(),
                    );
                    session.attention = true;
                    self.db.save_session(&session)?;
                    return Ok(json!({"accepted":true}));
                }
                let control = match request.method.as_str() {
                    "session.input" => {
                        let data = field(&request.params, "data")?.to_string();
                        if base64::engine::general_purpose::STANDARD
                            .decode(&data)?
                            .len()
                            > 4096
                        {
                            bail!("input exceeds 4096 bytes");
                        }
                        Control::Input { data }
                    }
                    "session.resize" => {
                        let rows = request.params["rows"]
                            .as_u64()
                            .filter(|n| (1..=500).contains(n))
                            .context("rows must be 1...500")?
                            as u16;
                        let cols = request.params["cols"]
                            .as_u64()
                            .filter(|n| (1..=500).contains(n))
                            .context("cols must be 1...500")?
                            as u16;
                        Control::Resize { rows, cols }
                    }
                    "session.interrupt" => Control::Interrupt,
                    _ => Control::Stop,
                };
                runner
                    .input
                    .as_ref()
                    .context("session control unavailable")?
                    .try_send(control)
                    .context("session control queue full or disconnected")?;
                if request.method == "session.stop" {
                    let mut session = self.db.session(id)?;
                    session.state = "stopping".into();
                    self.db.save_session(&session)?;
                }
                Ok(json!({"accepted":true}))
            }
            "session.output" => self.db.output(
                field(&request.params, "id")?,
                request.params["after"].as_i64().unwrap_or(0).max(0),
            ),
            "session.archive" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Archive {
                    id: String,
                    archived: bool,
                }
                let params: Archive = serde_json::from_value(request.params.clone())?;
                if self.reconciling.values().any(|id| *id == params.id) {
                    bail!(
                        "Workspace operation in progress; change chat visibility after it finishes"
                    );
                }
                let mut session = self.db.session(&params.id)?;
                if params.archived
                    && (matches!(session.state.as_str(), "preparing" | "running" | "stopping")
                        || self.runners.contains_key(&params.id))
                {
                    bail!("Stop the session before removing it. Its workspace and history will be retained.");
                }
                session.archived = params.archived;
                if params.archived {
                    session.attention = false;
                }
                self.db.save_session(&session)?;
                Ok(json!({}))
            }
            "atlas.erase" => {
                // CL6: the last step before the app deletes its data folder.
                // Every task must be stopped and its workspace cleaned up (or
                // never created); then Atlas's folder and lock leave each
                // repository's .git. Nothing is changed while anything blocks.
                // `check: true` only reports which tasks still have a workspace
                // or Git bookkeeping; the app cleans those it can before erasing.
                let check = request.params["check"].as_bool() == Some(true);
                if !self.runners.is_empty()
                    || self.merging
                    || !self.reconciling.is_empty()
                    || !self.git_writes.is_empty()
                    || !self.file_writes.is_empty()
                    || self
                        .repository_operations
                        .values()
                        .any(|o| o.thread.is_some())
                {
                    bail!("Stop running tasks and wait for workspace operations before removing Noon's data");
                }
                let mut blocking = vec![];
                for session in self.db.sessions()? {
                    if crate::workspace_cleanup_journal::fully_removed(&self.db.0, &session.id)? {
                        continue;
                    }
                    let never_created = !std::path::Path::new(&session.workspace).exists()
                        && crate::workspace_lifecycle::binding(&self.db.0, &session.id)?.is_none()
                        && crate::repository_identity::load_record(&self.db.0, &session.project_id)
                            .ok()
                            .and_then(|repository| {
                                let intent = iso_code::restricted::OwnerIntent::capture(
                                    &session.id,
                                    &session.project_id,
                                    &self.dir,
                                    repository.root(),
                                    repository.common(),
                                )
                                .ok()?;
                                iso_code::restricted::retained_entry(&intent).ok()
                            })
                            .is_none_or(|entry| entry.is_none());
                    if !never_created {
                        blocking.push(json!({"id":session.id,"title":session.title,
                            "folder_missing":!std::path::Path::new(&session.workspace).exists()}));
                    }
                }
                if check {
                    return Ok(json!({"pending":blocking}));
                }
                if !blocking.is_empty() {
                    return Ok(json!({"erased":false,"blocking":blocking}));
                }
                let projects: Vec<String> = self
                    .db
                    .0
                    .prepare("SELECT id FROM projects")?
                    .query_map([], |r| r.get(0))?
                    .collect::<rusqlite::Result<_>>()?;
                let mut kept = vec![];
                for id in projects {
                    if let Ok(repository) = crate::repository_identity::load_record(&self.db.0, &id)
                    {
                        match crate::workspace_cleanup_journal::forget_repository(&repository, None)
                        {
                            Ok(true) => {}
                            Ok(false) if !repository.common().join("atlas-iso").exists() => {}
                            Ok(false) => kept.push(json!({"path":repository.root(),
                                "reason":"Another copy of Noon still has workspaces in this project"})),
                            Err(error) => kept.push(
                                json!({"path":repository.root(),"reason":format!("{error:#}")}),
                            ),
                        }
                    }
                }
                Ok(json!({"erased":true,"repositories_kept":kept}))
            }
            "session.delete" => {
                // CL5: only after a full cleanup removed its workspace and Git
                // bookkeeping; the record and its history then go for good.
                let id = field(&request.params, "id")?;
                if self.runners.contains_key(id)
                    || self.merging
                    || self.git_writing(id)
                    || self.reconciling.values().any(|pending| pending == id)
                {
                    bail!("This task is busy; delete it after it finishes");
                }
                if !crate::workspace_cleanup_journal::fully_removed(&self.db.0, id)? {
                    bail!("Clean up this task's workspace before deleting it; its history is kept");
                }
                self.db.delete_session(id)?;
                if let Some(project) = self.live.drop_session(id) {
                    self.codegraph.drop_session(&project, id);
                }
                Ok(json!({}))
            }
            "session.acknowledge" => {
                if self
                    .reconciling
                    .values()
                    .any(|id| id == field(&request.params, "id").unwrap_or(""))
                {
                    bail!("Workspace operation in progress; acknowledge after it finishes");
                }
                let mut session = self.db.session(field(&request.params, "id")?)?;
                session.attention = false;
                self.db.save_session(&session)?;
                Ok(json!({}))
            }
            "session.workspace.cleanup.status" => {
                crate::workspace_cleanup_journal::status(&self.db.0, field(&request.params, "id")?)
            }
            "session.integration.merge" => self.merge(request.params.clone()),
            "session.integration.status" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Status {
                    request_id: String,
                }
                let p: Status = serde_json::from_value(request.params.clone())?;
                crate::merge::row(&self.db.0, &p.request_id)?.context("unknown merge request")
            }
            "project.repository.operation" | "project.repository.cancel" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Project {
                    id: String,
                }
                let p: Project = serde_json::from_value(request.params.clone())?;
                self.known_project(&p.id)?;
                let operation = self.repository_operations.get(&p.id);
                if request.method == "project.repository.cancel" {
                    // Not while it updates the checkout's files (GP3).
                    let cancelled = operation
                        .filter(|o| o.thread.is_some())
                        .is_some_and(|o| crate::git_panel::cancel(&o.record, &o.cancel));
                    return Ok(json!({"cancelled":cancelled}));
                }
                Ok(operation.map_or(Value::Null, |o| {
                    o.record
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .to_json(false)
                }))
            }
            "legacy.import" => self.import_legacy(&request.params),
            _ => bail!("unknown method: {}", request.method),
        }
    }
    /// Journals the attempt and starts it on the merge worker; returns at once. The app
    /// polls `session.integration.status`. A repeated `request_id` returns its row.
    fn merge(&mut self, value: Value) -> Result<Value> {
        let request: crate::merge::Request = serde_json::from_value(value)?;
        let request = request.validate()?;
        let session = self.db.session(&request.id)?;
        if session.state == "preparing" {
            bail!("Workspace is still preparing");
        }
        if crate::merge::row(&self.db.0, &request.request_id)?.is_some() {
            // A repeated request must match the original; it never starts a second attempt.
            return Ok(crate::merge::begin(&self.db.0, &request, &session, None)?.0);
        }
        if self.merging {
            bail!("Another merge or merge recovery is in progress; try again when it finishes");
        }
        if self.git_writing(&request.id) {
            bail!("A Git change is running in this task's workspace; merge after it finishes");
        }
        if self.saving_in_project(&session.project_id, true) {
            bail!("A file is being saved in this project; merge after it finishes");
        }
        if self.repository_operating(&session.project_id, true) {
            bail!("A pull, push or switch is running in this project; merge after it finishes");
        }
        if !self.reconciling.is_empty() {
            bail!("Workspace reconciliation is in progress; merge after it finishes");
        }
        let identity = crate::repository_identity::load(&self.db.0, &session.project_id)?;
        let workspaces = self
            .db
            .sessions()?
            .into_iter()
            .filter(|s| s.project_id == session.project_id)
            .map(|s| PathBuf::from(s.workspace))
            .collect();
        let (row, start) = crate::merge::begin(&self.db.0, &request, &session, Some(&identity))?;
        if start {
            let job = crate::merge::Job {
                request,
                session,
                common: identity.common().to_owned(),
                workspaces,
                database: self.dir.join("atlas.sqlite3"),
                repository_identity: identity,
            };
            let tx = self.tx.clone();
            self.merging = true;
            std::thread::spawn(move || {
                crate::merge::run(job, crate::merge::DEADLINE);
                let _ = tx.send(Message::Merged);
            });
        }
        Ok(row)
    }
    /// GP1: `session.git.stage`, `session.git.discard` and `session.git.commit`.
    /// Checks what the control loop knows (the task's state, merges, cleanup)
    /// and replies at once with a refusal, or starts the write on a worker of
    /// its own and replies when it ends (`Message::GitWrite`). One write per
    /// task at a time; another is `busy`.
    fn git_write(&mut self, request: &Request) -> Result<Option<Value>> {
        if request.version != protocol::VERSION {
            bail!("unsupported protocol version");
        }
        protocol::nonempty(&request.id, "request id", 128)?;
        let (id, operation) = crate::git_ops::Operation::parse(&request.method, &request.params)?;
        let session = self.db.session(&id)?;
        if self.git_writing(&id) {
            return Err(protocol::Busy(
                "A Git change or a save is already running in this task's workspace; try again when it finishes",
            )
            .into());
        }
        let operation = match operation {
            Ok(operation) => operation,
            Err(refusal) => return Ok(Some(refusal)),
        };
        let refused =
            |reason: &str, detail: &str| Ok(Some(crate::git_ops::refused(reason, detail)));
        if let Some(detail) = agent_working(&session) {
            return refused("agent_working", detail);
        }
        if self.merging || self.reconciling.values().any(|pending| pending == &id) {
            return refused(
                "merging",
                "A merge or workspace operation is in progress; try again when it finishes",
            );
        }
        if session.base_commit.is_none() {
            return refused(
                "workspace_unavailable",
                "This task's workspace was never created",
            );
        }
        let cleanup = crate::workspace_cleanup_journal::status(&self.db.0, &id)?;
        if !matches!(cleanup["kind"].as_str(), Some("not_requested" | "retained")) {
            return refused(
                "workspace_unavailable",
                "This task's workspace was cleaned up or has a cleanup pending",
            );
        }
        let common: String = self.db.0.query_row(
            "SELECT common_dir FROM projects WHERE id=?1",
            [&session.project_id],
            |r| r.get(0),
        )?;
        let cancel = Arc::new(AtomicBool::new(false));
        let job = crate::git_ops::Job {
            session,
            common: PathBuf::from(common),
            operation,
            cancel: Arc::clone(&cancel),
        };
        let tx = self.tx.clone();
        let reply_id = request.id.clone();
        let session_id = id.clone();
        let thread = std::thread::Builder::new()
            .name("atlas-git-write".into())
            .spawn(move || {
                let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    crate::git_ops::run(job)
                }))
                .unwrap_or_else(|_| Err(anyhow::anyhow!("The Git change ended unexpectedly")));
                let _ = tx.send(Message::GitWrite(
                    session_id,
                    Response::new(reply_id, result),
                ));
            })?;
        self.git_writes.insert(id, GitWrite { cancel, thread });
        Ok(None)
    }
    /// Whether a Git write (GP1) or a save (ED0) runs in this task's
    /// workspace: its merge, resume, cleanup, reconciliation and deletion wait.
    fn git_writing(&self, id: &str) -> bool {
        self.git_writes.contains_key(id)
            || self
                .file_writes
                .values()
                .any(|w| w.session.as_deref() == Some(id))
    }
    /// Whether a save (ED0) runs in this project's checkout, or with
    /// `tasks`, in any of its tasks' workspaces too.
    fn saving_in_project(&self, project: &str, tasks: bool) -> bool {
        self.file_writes
            .values()
            .any(|w| w.project == project && (tasks || w.session.is_none()))
    }
    /// ED0: `files.write`. Checks what the control loop knows (the request,
    /// another save of the same file, the task's agent, merges, repository
    /// operations, cleanup, the content) and replies at once with a refusal,
    /// or starts the save on a worker of its own and replies when it ends
    /// (`Message::FileWrite`). Nothing on disk is read here.
    fn file_write(&mut self, request: &Request) -> Result<Option<Value>> {
        use crate::file_write::{refused, BASE64_LIMIT};
        if request.version != protocol::VERSION {
            bail!("unsupported protocol version");
        }
        protocol::nonempty(&request.id, "request id", 128)?;
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct FilesWrite {
            root: FilesRoot,
            id: String,
            base64: String,
            expected_digest: String,
            #[serde(default)]
            mode: Option<u32>,
        }
        let p: FilesWrite = serde_json::from_value(request.params.clone())?;
        if !p.expected_digest.is_empty() && !crate::file_write::valid_digest(&p.expected_digest) {
            bail!(
                "expected_digest must be a lowercase SHA-256 hex digest, or empty to create a file"
            );
        }
        match p.mode {
            None => {}
            Some(0o644 | 0o755) if p.expected_digest.is_empty() => {}
            Some(0o644 | 0o755) => bail!("mode applies only to a file being created"),
            Some(_) => bail!("mode must be 0o644 or 0o755"),
        }
        let Ok(raw) = crate::files::decode_id(&p.id) else {
            return Ok(Some(refused("path_invalid", "Invalid file path")));
        };
        let (key_root, session_id) = match &p.root {
            FilesRoot::Session(id) => (format!("session:{id}"), Some(id.clone())),
            FilesRoot::Project(id) => (format!("project:{id}"), None),
        };
        // One save per file: APFS ignores case, so `A.txt` and `a.txt` are one.
        let key = format!(
            "{key_root}\0{}",
            String::from_utf8_lossy(&raw.to_ascii_lowercase())
        );
        if self.file_writes.contains_key(&key) {
            return Err(protocol::Busy(
                "This file is already being saved; try again when it finishes",
            )
            .into());
        }
        if self.file_writes.len() >= FILE_WRITES {
            return Err(protocol::Busy("Too many files are being saved; try again shortly").into());
        }
        let root = self.files_root(p.root.clone())?;
        let project_id = match &root {
            crate::files::Root::Session { session, .. } => session.project_id.clone(),
            crate::files::Root::Project { .. } => {
                let FilesRoot::Project(project) = &p.root else {
                    unreachable!()
                };
                project.clone()
            }
        };
        match &root {
            crate::files::Root::Session { session, .. } => {
                if let Some(detail) = agent_working(session) {
                    return Ok(Some(refused("agent_working", detail)));
                }
                if self.merging
                    || self
                        .reconciling
                        .values()
                        .any(|pending| *pending == session.id)
                {
                    return Ok(Some(refused(
                        "merging",
                        "A merge or workspace operation is in progress; try again when it finishes",
                    )));
                }
                if self.git_writes.contains_key(&session.id) {
                    return Err(protocol::Busy(
                        "A Git change is running in this task's workspace; save when it finishes",
                    )
                    .into());
                }
                if session.base_commit.is_none() {
                    return Ok(Some(refused(
                        "workspace_unavailable",
                        "This task's workspace was never created",
                    )));
                }
                let cleanup = crate::workspace_cleanup_journal::status(&self.db.0, &session.id)?;
                if !matches!(cleanup["kind"].as_str(), Some("not_requested" | "retained")) {
                    return Ok(Some(refused(
                        "workspace_unavailable",
                        "This task's workspace was cleaned up or has a cleanup pending",
                    )));
                }
            }
            crate::files::Root::Project { .. } => {
                let FilesRoot::Project(project) = &p.root else {
                    unreachable!()
                };
                if self.merging {
                    return Ok(Some(refused(
                        "merging",
                        "A merge is in progress; try again when it finishes",
                    )));
                }
                if self.repository_operating(project, true) {
                    return Ok(Some(refused(
                        "repository_operating",
                        "A pull, push or switch is running in this project; try again when it finishes",
                    )));
                }
            }
        }
        if p.base64.len() > BASE64_LIMIT + 4 {
            return Ok(Some(refused(
                "read_only",
                "Noon saves files up to 2 MiB; this content is larger",
            )));
        }
        let content = base64::engine::general_purpose::STANDARD
            .decode(p.base64.as_bytes())
            .context("base64 must be standard base64")?;
        if let Some(refusal) = crate::file_write::content_problem(&content) {
            return Ok(Some(refusal));
        }
        let write = crate::file_write::Request {
            raw,
            content,
            expected: (!p.expected_digest.is_empty()).then_some(p.expected_digest),
            mode: p.mode,
        };
        let cancel = Arc::new(AtomicBool::new(false));
        let stop = Arc::clone(&cancel);
        let tx = self.tx.clone();
        let reply_id = request.id.clone();
        let write_key = key.clone();
        let file_id = p.id;
        let session_task = session_id.clone();
        let thread = std::thread::Builder::new()
            .name("atlas-file-write".into())
            .spawn(move || {
                let deadline = Instant::now() + crate::file_write::DEADLINE;
                let live = || -> Result<()> {
                    if stop.load(Ordering::SeqCst) {
                        bail!("Noon is shutting down; the file wasn't changed");
                    }
                    if Instant::now() >= deadline {
                        bail!("Saving took too long; the file wasn't changed");
                    }
                    Ok(())
                };
                // A task's watcher is told the save is the user's just before
                // the file takes its new content, and waits at most a second.
                let mut announce = || {
                    let Some(session) = &session_id else { return };
                    let until = protocol::now() + crate::file_write::own_write_window_ms() as i64;
                    let (ack, acked) = mpsc::sync_channel(1);
                    if tx
                        .send(Message::OwnWrite(
                            session.clone(),
                            file_id.clone(),
                            until,
                            ack,
                        ))
                        .is_ok()
                    {
                        let _ = acked.recv_timeout(Duration::from_secs(1));
                    }
                };
                let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    let git = root.reader(deadline)?;
                    live()?;
                    crate::file_write::write_at(
                        &git.root,
                        &write,
                        &live,
                        crate::file_write::Hooks {
                            before_check: &mut || {},
                            before_swap: &mut announce,
                        },
                    )
                }))
                .unwrap_or_else(|_| Err(anyhow::anyhow!("Saving ended unexpectedly")));
                let _ = tx.send(Message::FileWrite(
                    write_key,
                    Response::new(reply_id, result),
                ));
            })?;
        self.file_writes.insert(
            key,
            FileWrite {
                cancel,
                thread,
                project: project_id,
                session: session_task,
            },
        );
        Ok(None)
    }
    /// OwnWrite: tells a task's watcher a save is the user's. Nothing to tell
    /// when the task's agent no longer runs (no watcher).
    fn own_write(&mut self, session: &str, file_id: String, until: i64) {
        if let Some(input) = self
            .runners
            .get(session)
            .filter(|r| !r.preparing)
            .and_then(|r| r.input.as_ref())
        {
            let _ = input.try_send(Control::OwnWrite {
                path: file_id,
                until,
            });
        }
    }
    /// Whether a repository operation (GP3) runs in this project; with
    /// `merge_conflicts`, only one that can't run beside a merge (any but fetch).
    fn repository_operating(&self, project: &str, merge_conflicts: bool) -> bool {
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
    /// GP3: at start, each project's update marker becomes its last operation:
    /// a stored outcome as is, an unknown one through `git_panel::recover` on
    /// a worker (the project is busy meanwhile).
    fn restore_repository_operations(&mut self) {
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
    /// GP3: `project.repository.operate`. Checks what the control loop knows
    /// (another operation, merges, workspace cleanup) and refuses at once, or
    /// starts the operation on a worker of its own, which replies once Git's
    /// state is checked (`started` or `refused`) and runs on.
    fn repository_operate(&mut self, request: &Request) -> Result<Option<Value>> {
        if request.version != protocol::VERSION {
            bail!("unsupported protocol version");
        }
        protocol::nonempty(&request.id, "request id", 128)?;
        let (project, kind) = crate::git_panel::parse_operate(&request.params)?;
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
    /// At shutdown: asks running Git writes to stop (SIGINT first, so Git
    /// removes its lock files and hook frameworks put set-aside changes back)
    /// and waits for them, at most 10 s. A worker still running after
    /// that is left to end on its own; its reply has no reader.
    fn stop_git_writes(&mut self) {
        for write in self.git_writes.values() {
            write.cancel.store(true, Ordering::SeqCst);
        }
        // Saves (ED0) stop before their file takes the new content, removing
        // their temporary file; one already past that point finishes.
        for write in self.file_writes.values() {
            write.cancel.store(true, Ordering::SeqCst);
        }
        // Repository operations (GP3) are stopped the same way.
        for operation in self.repository_operations.values() {
            operation.cancel.store(true, Ordering::SeqCst);
        }
        // A hook gets 5 s to clean up on SIGINT, then 2 s on SIGTERM. Shutdown
        // reaches here more than once; the wait is counted from the first.
        let deadline = *self
            .stop_deadline
            .get_or_insert_with(|| Instant::now() + Duration::from_secs(10));
        let running = |server: &Self| {
            server.git_writes.values().any(|w| !w.thread.is_finished())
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
    fn start(&mut self, value: Value) -> Result<Value> {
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
    /// Starts an ended Claude Code or Codex task's agent again in its retained
    /// workspace, continuing its conversation (`claude --resume`, `codex resume
    /// --last` in the task's own folder). The same task, branch and history; its
    /// workspace must still be the one Atlas created and still own.
    fn resume(&mut self, value: Value) -> Result<Value> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Resume {
            id: String,
        }
        let p: Resume = serde_json::from_value(value)?;
        let id = uuid::Uuid::parse_str(&p.id)?.to_string();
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
        if self.runners.len() >= MAX_RUNNING {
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
        // The old agent may have left the terminal in a full-screen or special
        // mode when it ended; reset those before its resumed output.
        self.db.append_output(&id, RESUME_MARKER.as_bytes())?;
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
    fn prepare(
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
    fn launch(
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
    /// Starts the terminal supervisor for a session whose workspace is proven.
    fn supervise(
        &mut self,
        session: &Session,
        identity: crate::repository_identity::Repository,
        worktree: crate::repository_identity::Worktree,
        owner_intent: iso_code::restricted::OwnerIntent,
        owner_record: iso_code::restricted::OwnerRecord,
        resume: bool,
    ) -> Result<()> {
        let id = session.id.as_str();
        let mut child = Command::new(std::env::current_exe()?)
            .arg("supervise")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?;
        let mut input = child.stdin.take().unwrap();
        let stdout = child.stdout.take().unwrap();
        let generation = SUPERVISOR_GENERATION.fetch_add(1, Ordering::Relaxed);
        let mut runner = Runner {
            child,
            input: None,
            preparing: false,
            locked: true,
            waiting: false,
            generation,
            since: Instant::now(),
            repository_identity: identity.clone(),
            owner_intent,
        };
        let mut specification = serde_json::to_value(session)?;
        specification["resume"] = json!(resume);
        specification["login_environment"] = json!(crate::login_env::environment());
        // AC2: the hook commands read the agents' facts from here.
        specification["data_dir"] = json!(self.dir);
        specification["git_common_dir"] = json!(identity.common());
        specification["repository_identity"] = serde_json::to_value(identity)?;
        specification["worktree_identity"] = serde_json::to_value(worktree)?;
        specification["atlas_owner_record"] = serde_json::to_value(owner_record)?;
        writeln!(input, "{}", specification)?;
        let (tx, rx) = mpsc::sync_channel(32);
        std::thread::spawn(move || control_writer(&mut input, rx));
        runner.input = Some(tx);
        let tx = self.tx.clone();
        let id_copy = id.to_owned();
        std::thread::spawn(move || {
            let mut reader = BufReader::new(stdout);
            while let Ok(Some(frame)) = protocol::read_frame(&mut reader) {
                let Ok(event) = serde_json::from_slice(&frame) else {
                    break;
                };
                if tx
                    .send(Message::Session(id_copy.clone(), generation, event))
                    .is_err()
                {
                    return;
                }
            }
            let _ = tx.send(Message::Lost(id_copy, generation));
        });
        self.runners.insert(id.to_owned(), runner);
        Ok(())
    }
    fn known_project(&self, id: &str) -> Result<()> {
        self.db
            .0
            .query_row("SELECT 1 FROM projects WHERE id=?1", [id], |_| Ok(()))
            .map_err(|_| anyhow::anyhow!("Unknown project"))
    }
    fn inspect(&mut self, request: &Request) -> Result<()> {
        if request.version != protocol::VERSION {
            bail!("unsupported protocol version");
        }
        protocol::nonempty(&request.id, "request id", 128)?;
        if self.inspections.len() >= 2 {
            return Err(protocol::Busy(
                "Two repository inspections are already in progress; refresh shortly",
            )
            .into());
        }
        if request.method == "session.workspace.cleanup.commit" {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct CleanupCommit {
                request: crate::workspace_cleanup_journal::Request,
                external_writers_closed: bool,
            }
            let params: CleanupCommit = serde_json::from_value(request.params.clone())?;
            let id = params.request.session_id.clone();
            let files = self
                .reconciliation_database
                .as_ref()
                .map_err(|error| anyhow::anyhow!("{error}"))?
                .clone();
            files.validate_connection(&self.db.0)?;
            let session = self.db.session(&id)?;
            if self.runners.contains_key(&id)
                || !matches!(
                    session.state.as_str(),
                    "stopped" | "exited" | "failed" | "interrupted"
                )
            {
                bail!("Stop the session before cleanup; no files removed");
            }
            if self.merging
                || self.git_writing(&id)
                || self.reconciling.values().any(|pending| pending == &id)
                || self.repository_operating(&session.project_id, false)
            {
                bail!("Merge or workspace operation in progress; refresh after it finishes");
            }
            if !params.external_writers_closed {
                bail!("Close external editors and terminals through deletion, then confirm");
            }
            let repository =
                crate::repository_identity::load_record(&self.db.0, &session.project_id)?;
            let data = self.dir.clone();
            let key = self.next_inspection;
            self.queue_inspection(request.id.clone(), move || {
                crate::inspection::retained_operation(|| {
                    crate::workspace_cleanup_journal::commit(
                        session,
                        repository,
                        &data,
                        files,
                        params.request,
                        params.external_writers_closed,
                    )
                })
            })?;
            self.reconciling.insert(key, id);
            return Ok(());
        }
        if request.method == "session.workspace.cleanup.finish" {
            // CL8: the user's confirmed finish of a cleanup interrupted while
            // deleting. It deletes no file (see `finish_interrupted`).
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct CleanupFinish {
                id: String,
                confirmed: bool,
            }
            let params: CleanupFinish = serde_json::from_value(request.params.clone())?;
            protocol::nonempty(&params.id, "session id", 128)?;
            if !params.confirmed {
                bail!("Confirm finishing the interrupted cleanup; nothing was changed");
            }
            let files = self
                .reconciliation_database
                .as_ref()
                .map_err(|error| anyhow::anyhow!("{error}"))?
                .clone();
            files.validate_connection(&self.db.0)?;
            let session = self.db.session(&params.id)?;
            if self.runners.contains_key(&params.id)
                || !matches!(
                    session.state.as_str(),
                    "stopped" | "exited" | "failed" | "interrupted"
                )
            {
                bail!("Stop the session before finishing its cleanup; nothing was changed");
            }
            if self.merging
                || self.git_writing(&params.id)
                || self
                    .reconciling
                    .values()
                    .any(|pending| pending == &params.id)
                || self.repository_operating(&session.project_id, false)
            {
                bail!("Merge or workspace operation in progress; refresh after it finishes");
            }
            let repository =
                crate::repository_identity::load_record(&self.db.0, &session.project_id)?;
            let data = self.dir.clone();
            let key = self.next_inspection;
            let id = params.id.clone();
            self.queue_inspection(request.id.clone(), move || {
                crate::inspection::retained_operation(|| {
                    crate::workspace_cleanup_journal::finish_interrupted(
                        session, repository, &data, files,
                    )
                })
            })?;
            self.reconciling.insert(key, id);
            return Ok(());
        }
        if request.method == "session.workspace.cleanup.preview" {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct CleanupPreview {
                id: String,
                /// Absent: the merged-into, checked-out or default branch.
                #[serde(default)]
                target_ref: Option<String>,
            }
            let params: CleanupPreview = serde_json::from_value(request.params.clone())?;
            protocol::nonempty(&params.id, "session id", 128)?;
            if let Some(target) = &params.target_ref {
                protocol::nonempty(target, "target ref", 255)?;
            }
            let files = self
                .reconciliation_database
                .as_ref()
                .map_err(|error| anyhow::anyhow!("{error}"))?
                .clone();
            files.validate_connection(&self.db.0)?;
            let session = self.db.session(&params.id)?;
            if self.runners.contains_key(&params.id)
                || !matches!(
                    session.state.as_str(),
                    "stopped" | "exited" | "failed" | "interrupted"
                )
            {
                bail!("Stop the session before previewing cleanup; no files removed");
            }
            if self.merging
                || self.git_writing(&params.id)
                || self.reconciling.values().any(|id| *id == params.id)
            {
                bail!("Merge or workspace recovery is in progress; refresh later");
            }
            let repository =
                crate::repository_identity::load_record(&self.db.0, &session.project_id)?;
            let data = self.dir.clone();
            return self.queue_inspection(request.id.clone(), move || {
                crate::workspace_cleanup_preview::preview(
                    session,
                    repository,
                    &data,
                    files,
                    params.target_ref,
                )
            });
        }
        if matches!(
            request.method.as_str(),
            "session.workspace.reconcile"
                | "session.workspace.adopt"
                | "session.workspace.record_incomplete"
        ) {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct Reconcile {
                id: String,
            }
            let params: Reconcile = serde_json::from_value(request.params.clone())?;
            let database_files = self
                .reconciliation_database
                .as_ref()
                .map_err(|error| anyhow::anyhow!("{error}"))?
                .clone();
            database_files.validate_connection(&self.db.0)?;
            let session = self.db.session(&params.id)?;
            if self.runners.contains_key(&params.id)
                || !matches!(
                    session.state.as_str(),
                    "stopped" | "exited" | "failed" | "interrupted"
                )
            {
                bail!("Stop the session before reconciling its retained workspace");
            }
            if self.merging
                || self.git_writing(&params.id)
                || self.reconciling.values().any(|id| *id == params.id)
                || self.repository_operating(&session.project_id, false)
            {
                bail!("A merge, recovery, reconciliation or repository operation is already in progress; retry after it finishes");
            }
            let repository =
                crate::repository_identity::load_record(&self.db.0, &session.project_id)?;
            let data = self.dir.clone();
            let method = request.method.clone();
            let key = self.next_inspection;
            self.queue_inspection(request.id.clone(), move || {
                crate::inspection::retained_operation(|| match method.as_str() {
                    "session.workspace.adopt" => {
                        crate::workspace_adoption::adopt(session, repository, &data, database_files)
                    }
                    "session.workspace.record_incomplete" => crate::workspace_incomplete::record(
                        session,
                        repository,
                        &data,
                        database_files,
                    ),
                    _ => crate::workspace_reconciliation::reconcile(
                        session,
                        repository,
                        &data,
                        database_files,
                    ),
                })
            })?;
            self.reconciling.insert(key, params.id);
            return Ok(());
        }
        if request.method == "session.workspace.inspect" {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct InspectWorkspace {
                id: String,
            }
            let params: InspectWorkspace = serde_json::from_value(request.params.clone())?;
            let session = self.db.session(&params.id)?;
            let repository =
                crate::repository_identity::load_record(&self.db.0, &session.project_id);
            let binding = crate::workspace_lifecycle::binding(&self.db.0, &params.id);
            let data = self.dir.clone();
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::workspace_lifecycle::inspect(session, repository, binding, &data)
            });
        }
        if matches!(
            request.method.as_str(),
            "project.graph" | "project.graph.files" | "project.graph.evidence"
        ) {
            let query = graph::Request::parse(&request.method, request.params.clone())?;
            let (root, common): (String, String) = self.db.0.query_row(
                "SELECT path,common_dir FROM projects WHERE id=?1",
                [query.project_id()],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            let configuration =
                crate::graph_config::Configuration::read(&self.db, query.project_id())?;
            let id = request.id.clone();
            let index = self.graph_index.clone();
            return self.queue_inspection(id, move || {
                index.inspect_configured(
                    query,
                    Path::new(&root),
                    Path::new(&common),
                    &configuration,
                )
            });
        }
        if request.method == "project.architecture.evidence" {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct EvidenceRequest {
                id: String,
                publication_id: String,
                #[serde(default)]
                relation_id: Option<String>,
                #[serde(default)]
                entity_id: Option<String>,
                #[serde(default)]
                cursor: Option<String>,
                limit: usize,
            }
            let p: EvidenceRequest = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let publication = self.architecture.publication(&p.id, &p.publication_id)?;
            let (page, next) = crate::architecture::store::proof_page(
                &publication,
                p.relation_id.as_deref(),
                p.entity_id.as_deref(),
                p.cursor.as_deref(),
                p.limit,
            )?;
            let steps: Vec<_> = page
                .into_iter()
                .map(|(evidence, claim)| (evidence.clone(), claim.map(str::to_owned)))
                .collect();
            // Decode the record only; the owned job validates before any file access.
            let identity = crate::repository_identity::load_record(&self.db.0, &p.id)?;
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::architecture::evidence::items(&identity, steps, next)
            });
        }
        if request.method == "session.integration.preflight" {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct Preflight {
                id: String,
                #[serde(default)]
                target_ref: Option<String>,
            }
            let p: Preflight = serde_json::from_value(request.params.clone())?;
            let session = self.db.session(&p.id)?;
            if session.state == "preparing" {
                bail!("Workspace is still preparing");
            }
            if let Some(target) = &p.target_ref {
                crate::integration::target_ref(target)?;
            }
            // Decode the bounded historical record here; all filesystem/Git
            // validation belongs to the owned inspection job, not controls.
            let identity =
                crate::repository_identity::load_record(&self.db.0, &session.project_id)?;
            // Every Atlas workspace in this project, so a target checked out under an
            // agent is identified rather than treated as an ordinary linked worktree.
            let workspaces = self
                .db
                .sessions()?
                .into_iter()
                .filter(|s| s.project_id == session.project_id)
                .map(|s| PathBuf::from(s.workspace))
                .collect();
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                identity.validate()?;
                let result =
                    crate::integration::preflight(session, &identity, p.target_ref, workspaces)?;
                identity.validate()?;
                Ok(result)
            });
        }
        if matches!(
            request.method.as_str(),
            "files.list" | "files.read" | "files.find"
        ) {
            return self.inspect_files(request);
        }
        if request.method == "files.highlight" {
            // HL0: spans for text the app holds; reads nothing.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct FilesHighlight {
                language: String,
                content: String,
            }
            let p: FilesHighlight = serde_json::from_value(request.params.clone())?;
            let id = request.id.clone();
            return self
                .queue_inspection(id, move || crate::files::highlight(&p.language, &p.content));
        }
        if request.method == "project.map.files" {
            // LM6: the code graph's files for the whole map, paged.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct MapFiles {
                id: String,
                #[serde(default)]
                cursor: Option<String>,
            }
            let p: MapFiles = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::codegraph::query::files(&dir, p.cursor.as_deref())
            });
        }
        if request.method == "project.map.live" {
            // LM5a: each task's overlay, the files it changed against the base.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct MapLive {
                id: String,
            }
            let p: MapLive = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let known: std::collections::BTreeSet<String> = self
                .db
                .sessions()?
                .into_iter()
                .filter(|s| s.project_id == p.id)
                .map(|s| s.id)
                .collect();
            let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
            let id = request.id.clone();
            return self.queue_inspection(id, move || crate::codegraph::query::live(&dir, &known));
        }
        if request.method == "project.coordination.read" {
            // CO1: where the tasks' changes meet (shared paths, delete/modify).
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct CoordinationRead {
                id: String,
                /// CO2: how far dependencies are followed (2 by default, 3 at most).
                depth: Option<usize>,
            }
            let p: CoordinationRead = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let known: std::collections::BTreeSet<String> = self
                .db
                .sessions()?
                .into_iter()
                .filter(|s| s.project_id == p.id)
                .map(|s| s.id)
                .collect();
            let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
            let id = request.id.clone();
            let project = p.id.clone();
            let depth = p
                .depth
                .unwrap_or(crate::codegraph::coordination::DEFAULT_DEPTH);
            // CO3: the forecasts, against the revision now.
            let forecasts = self.forecasts.reader();
            let revision = self.codegraph.coordination()[&project]["revision"].as_u64();
            return self.queue_inspection(id, move || {
                let mut reply = crate::codegraph::coordination::read(&dir, &known, depth, true)?;
                reply["project_id"] = serde_json::json!(project);
                forecasts.annotate(&project, &mut reply, revision);
                Ok(reply)
            });
        }
        if request.method == "session.symbol_changes" {
            // LM10b: a task's changed definitions against the base (an
            // unknown task is an error).
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct SymbolChanges {
                id: String,
            }
            let p: SymbolChanges = serde_json::from_value(request.params.clone())?;
            let session = self.db.session(&p.id)?;
            let dir = crate::architecture::jobs::project_directory(
                self.architecture.data(),
                &session.project_id,
            );
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::codegraph::query::symbol_changes(&dir, &p.id)
            });
        }
        if request.method == "project.map.symbols" {
            // LM10: a file's definitions, the base's and a task's own.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct MapSymbols {
                id: String,
                path: String,
                session: Option<String>,
            }
            let p: MapSymbols = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let known: std::collections::BTreeSet<String> = self
                .db
                .sessions()?
                .into_iter()
                .filter(|s| s.project_id == p.id)
                .map(|s| s.id)
                .collect();
            let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::codegraph::query::symbols(&dir, &p.path, p.session.as_deref(), &known)
            });
        }
        if request.method == "session.footprint" {
            // ND4: a task's changed files by the system that owns them.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct Footprint {
                id: String,
                cursor: Option<String>,
            }
            let p: Footprint = serde_json::from_value(request.params.clone())?;
            let session = self.db.session(&p.id)?;
            let known: std::collections::BTreeSet<String> = self
                .db
                .sessions()?
                .into_iter()
                .filter(|s| s.project_id == session.project_id)
                .map(|s| s.id)
                .collect();
            let dir = crate::architecture::jobs::project_directory(
                self.architecture.data(),
                &session.project_id,
            );
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::codegraph::query::footprint(&dir, &p.id, &known, p.cursor.as_deref())
            });
        }
        if request.method == "project.map.live_edges" {
            // LM5d: a task's overlay edges, the resolved imports of its changed files.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct MapLiveEdges {
                id: String,
                session: String,
                cursor: Option<String>,
            }
            let p: MapLiveEdges = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let known: std::collections::BTreeSet<String> = self
                .db
                .sessions()?
                .into_iter()
                .filter(|s| s.project_id == p.id)
                .map(|s| s.id)
                .collect();
            let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::codegraph::query::live_edges(&dir, &p.session, &known, p.cursor.as_deref())
            });
        }
        if request.method == "project.map.edges" {
            // LM6: file-to-file edges between two owners' files; LM8d: or among
            // lists of owners (the frames in view).
            #[derive(Deserialize)]
            #[serde(untagged)]
            enum Owners {
                One(String),
                Many(Vec<String>),
            }
            impl Owners {
                fn list(self) -> Vec<String> {
                    match self {
                        Owners::One(owner) => vec![owner],
                        Owners::Many(owners) => owners,
                    }
                }
            }
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct MapEdges {
                id: String,
                revision: i64,
                from: Owners,
                to: Owners,
                #[serde(default)]
                limit: Option<usize>,
            }
            let p: MapEdges = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::codegraph::query::edges_among(
                    &dir,
                    p.revision,
                    &p.from.list(),
                    &p.to.list(),
                    p.limit.unwrap_or(crate::codegraph::query::MAX_EDGES),
                )
            });
        }
        if request.method == "project.map.communities" {
            // MS10: the whole map's communities.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct Communities {
                id: String,
                revision: i64,
            }
            let p: Communities = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::codegraph::query::communities(&dir, p.revision)
            });
        }
        if request.method == "project.map.file_edges" {
            // MS9: a file's connections, for the inspector.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct FileEdges {
                id: String,
                revision: i64,
                path: String,
            }
            let p: FileEdges = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::codegraph::query::file_edges(&dir, p.revision, &p.path)
            });
        }
        if request.method == "project.map.edge_summary" {
            // MS6: the whole map's bundles: owner pairs by confidence.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct EdgeSummary {
                id: String,
                revision: i64,
            }
            let p: EdgeSummary = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::codegraph::query::edge_summary(&dir, p.revision)
            });
        }
        if request.method == "project.architecture.files" {
            // WB0: the files an entity stands for, from a fresh listing.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct EntityFiles {
                id: String,
                entity_id: String,
                /// Absent: the default tier's publication.
                #[serde(default)]
                publication_id: Option<String>,
                #[serde(default)]
                cursor: Option<String>,
                #[serde(default)]
                limit: Option<usize>,
            }
            let p: EntityFiles = serde_json::from_value(request.params.clone())?;
            self.known_project(&p.id)?;
            let publication = match &p.publication_id {
                Some(publication_id) => self.architecture.publication(&p.id, publication_id)?,
                None => self.architecture.current(&p.id)?,
            };
            let query = crate::architecture::entity_files::Query::new(
                publication,
                &p.entity_id,
                p.cursor.as_deref(),
                p.limit.unwrap_or(crate::architecture::entity_files::LIMIT),
            )?;
            // Decode the record only; the owned job validates before any file access.
            let identity = crate::repository_identity::load_record(&self.db.0, &p.id)?;
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::architecture::entity_files::page(&identity, query)
            });
        }
        if request.method == "project.repository.status" {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct Status {
                id: String,
            }
            let p: Status = serde_json::from_value(request.params.clone())?;
            self.db.require_visible_project(&p.id)?;
            let (root, common): (String, String) = self.db.0.query_row(
                "SELECT path,common_dir FROM projects WHERE id=?1",
                [&p.id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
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
            let id = request.id.clone();
            return self.queue_inspection(id, move || {
                crate::git_panel::status(Path::new(&root), Path::new(&common), &sessions, operation)
            });
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Inspect {
            id: String,
            #[serde(default)]
            file_id: Option<String>,
        }
        let p: Inspect = serde_json::from_value(request.params.clone())?;
        let session = self.db.session(&p.id)?;
        if session.state == "preparing" {
            bail!("Workspace is still preparing");
        }
        let (root, common): (String, String) = self.db.0.query_row(
            "SELECT path,common_dir FROM projects WHERE id=?1",
            [&session.project_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let patch = request.method == "session.diff";
        if patch && p.file_id.is_none() {
            bail!("missing file_id");
        }
        let id = request.id.clone();
        self.queue_inspection(id, move || {
            let review = review::Review::new(session, Path::new(&common), Path::new(&root))?;
            if patch {
                review.patch(p.file_id.as_deref().unwrap())
            } else {
                review.summary()
            }
        })
    }
    /// FV1: `files.list` and `files.read` (and WB0's `files.find`) on the inspection lane. The root is
    /// resolved here from the database; all filesystem and Git reads happen in
    /// the job.
    fn inspect_files(&mut self, request: &Request) -> Result<()> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct FilesList {
            root: FilesRoot,
            #[serde(default)]
            dir: String,
            #[serde(default)]
            limit: Option<usize>,
            #[serde(default)]
            include_ignored: bool,
            /// Off: skip the review that supplies `status` (FV2's app).
            #[serde(default = "status_default")]
            status: bool,
        }
        fn status_default() -> bool {
            true
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct FilesRead {
            root: FilesRoot,
            id: String,
            /// HL0: spans for a text file of a known language.
            #[serde(default)]
            highlight: bool,
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct FilesFind {
            root: FilesRoot,
            query: String,
            #[serde(default)]
            limit: Option<usize>,
        }
        let resolve = |server: &Self, root: FilesRoot| -> Result<crate::files::Root> {
            if let FilesRoot::Session(id) = &root {
                if server.db.session(id)?.state == "preparing" {
                    bail!("Workspace is still preparing");
                }
            }
            server.files_root(root)
        };
        let id = request.id.clone();
        if request.method == "files.list" {
            let p: FilesList = serde_json::from_value(request.params.clone())?;
            let limit = p.limit.unwrap_or(crate::files::LIST_LIMIT);
            let root = resolve(self, p.root)?;
            self.queue_inspection(id, move || {
                crate::files::list(root, &p.dir, limit, p.include_ignored, p.status)
            })
        } else if request.method == "files.find" {
            let p: FilesFind = serde_json::from_value(request.params.clone())?;
            let limit = p.limit.unwrap_or(crate::files::FIND_LIMIT);
            let root = resolve(self, p.root)?;
            self.queue_inspection(id, move || crate::files::find(root, &p.query, limit))
        } else {
            let p: FilesRead = serde_json::from_value(request.params.clone())?;
            let root = resolve(self, p.root)?;
            self.queue_inspection(id, move || crate::files::read(root, &p.id, p.highlight))
        }
    }
    /// The root a `files.*` request names, from the database. Nothing on
    /// disk is read here.
    fn files_root(&self, root: FilesRoot) -> Result<crate::files::Root> {
        let project = |id: &str| -> Result<(String, String)> {
            Ok(self.db.0.query_row(
                "SELECT path,common_dir FROM projects WHERE id=?1",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?)
        };
        match root {
            FilesRoot::Session(id) => {
                let session = self.db.session(&id)?;
                let (path, common) = project(&session.project_id)?;
                Ok(crate::files::Root::Session {
                    session: Box::new(session),
                    common: PathBuf::from(common),
                    project_root: PathBuf::from(path),
                })
            }
            FilesRoot::Project(id) => {
                self.db.require_visible_project(&id)?;
                let (path, common) = project(&id)?;
                Ok(crate::files::Root::Project {
                    path: PathBuf::from(path),
                    common: PathBuf::from(common),
                })
            }
        }
    }
    fn queue_inspection(
        &mut self,
        id: String,
        operation: impl FnOnce() -> Result<Value> + Send + 'static,
    ) -> Result<()> {
        let key = self.next_inspection;
        self.next_inspection = key
            .checked_add(1)
            .context("Inspection identity exhausted")?;
        let tx = self.tx.clone();
        let job = crate::inspection::Job::spawn(move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(operation))
                .unwrap_or_else(|_| {
                    Err(anyhow::anyhow!("Repository inspection ended unexpectedly"))
                });
            let _ = tx.send(Message::Inspection(key, Response::new(id, result)));
        })?;
        self.inspections.insert(key, job);
        Ok(())
    }
    fn event(&mut self, id: &str, event: Event) -> Result<()> {
        // Late events after an explicit cancel cannot resurrect a session.
        if !self.runners.contains_key(id) {
            return Ok(());
        }
        if let Event::Output { data } = event {
            let bytes = base64::engine::general_purpose::STANDARD.decode(data)?;
            self.busy.printed(id, Instant::now());
            let (pending, _) = self
                .pending_output
                .entry(id.to_owned())
                .or_insert_with(|| (Vec::new(), Instant::now()));
            pending.extend_from_slice(&bytes);
            if pending.len() >= OUTPUT_BATCH_BYTES {
                self.flush_output(id)?;
            }
            return Ok(());
        }
        // Output before an exit or state change is stored before it.
        self.flush_output(id)?;
        let mut session = self.db.session(id)?;
        match event {
            Event::Started => {
                if session.state == "preparing" {
                    diag!("session {id}: started ({})", session.provider);
                    session.state = "running".into();
                    // LM4: its worktree's changes go to the code graph.
                    self.live.start(
                        id,
                        &session.project_id,
                        PathBuf::from(&session.workspace),
                        Instant::now(),
                        crate::protocol::now(),
                    );
                    session.attention = matches!(
                        session.integration.as_deref(),
                        Some("claude_hooks" | "codex_hooks")
                    );
                }
            }
            Event::Exited { code } if session.state == "preparing" => {
                // SK2b review: a supervisor that ends before its agent started,
                // unasked. Failed, never a transition that stops the runtime.
                self.live.stop(id);
                diag!("session {id}: its supervisor ended before the agent started (exit code {code})");
                session.state = "failed".into();
                session.exit_code = Some(code);
                session.error = Some(
                    "The agent's supervisor ended before the agent started. Workspace retained."
                        .into(),
                );
                session.attention = true;
                self.reap(id);
            }
            Event::Exited { code } => {
                self.live.stop(id);
                let stopped = session.state == "stopping";
                session.state = if stopped { "stopped" } else { "exited" }.into();
                diag!("session {id}: {} with exit code {code}", session.state);
                session.exit_code = Some(code);
                session.attention = !stopped
                    && (code != 0
                        || matches!(
                            session.integration.as_deref(),
                            Some("claude_hooks" | "codex_hooks")
                        ));
                self.reap(id);
            }
            Event::Error { message } => {
                diag!("session {id}: error: {message}");
                session.error = Some(message);
                session.attention = true;
            }
            Event::Agent { state } => {
                if session.state != "running"
                    || !matches!(
                        session.integration.as_deref(),
                        Some("claude_hooks" | "codex_hooks")
                    )
                {
                    return Ok(());
                }
                if !matches!(
                    state.as_str(),
                    "connecting"
                        | "ready"
                        | "working"
                        | "background"
                        | "approval"
                        | "input"
                        | "review"
                        | "error"
                ) {
                    bail!("Unknown provider state");
                }
                session.attention = matches!(
                    state.as_str(),
                    "connecting" | "ready" | "approval" | "input" | "review" | "error"
                ) || session.error.is_some();
                session.agent_state = Some(state);
            }
            Event::Git { observation } | Event::Workspace { observation } => {
                if session.state != "running" {
                    return Ok(());
                }
                let removal = observation.source == crate::workspace_watch::SOURCE
                    && observation.kind == "edit"
                    && observation.value == crate::workspace_watch::REMOVE;
                if observation.source == crate::workspace_watch::SOURCE
                    && observation.kind == "edit"
                    && !removal
                {
                    self.busy.wrote(id, Instant::now());
                }
                self.live.observe(
                    id,
                    &observation.source,
                    &observation.kind,
                    &observation.value,
                    observation.file_id.as_deref(),
                    Instant::now(),
                    crate::protocol::now(),
                );
                // SK2c: a removal is for the code graph's deltas only; the
                // journal (the map's touches, presence) keeps writes.
                if removal {
                    return Ok(());
                }
                let tx = self.db.0.unchecked_transaction()?;
                crate::activity::append(
                    &tx,
                    &crate::activity::Observation {
                        session_id: session.id,
                        project_id: session.project_id,
                        at: crate::protocol::now(),
                        source: observation.source,
                        kind: observation.kind,
                        value: observation.value,
                        file_id: observation.file_id,
                        actor_id: None,
                        call_id: None,
                        text: None,
                    },
                )?;
                return Ok(tx.commit()?);
            }
            Event::Activity { observation } => {
                if session.state != "running"
                    || !matches!(
                        session.integration.as_deref(),
                        Some("claude_hooks" | "codex_hooks")
                    )
                {
                    return Ok(());
                }
                self.live.observe(
                    id,
                    session.integration.as_deref().unwrap_or_default(),
                    &observation.kind,
                    &observation.value,
                    observation.file_id.as_deref(),
                    Instant::now(),
                    crate::protocol::now(),
                );
                let tx = self.db.0.unchecked_transaction()?;
                crate::activity::append(
                    &tx,
                    &crate::activity::Observation {
                        session_id: session.id,
                        project_id: session.project_id,
                        at: crate::protocol::now(),
                        source: session.integration.unwrap(),
                        kind: observation.kind,
                        value: observation.value,
                        file_id: observation.file_id,
                        actor_id: observation.actor_id,
                        call_id: observation.call_id,
                        text: observation.text,
                    },
                )?;
                return Ok(tx.commit()?);
            }
            _ => {}
        }
        self.db.save_session(&session)
    }
    /// LM4: the code graph hears of each task's worktree changes: finished
    /// deltas free their task, a new base lists its project's tasks again, and
    /// the deltas now due are sent.
    fn dispatch_live(&mut self) {
        let (now, at) = (Instant::now(), crate::protocol::now());
        for (session, finished) in self.codegraph.take_finished() {
            self.live.done(&session, finished, now, at);
        }
        for project in self.codegraph.take_rebased() {
            self.live.base_changed(&project, now, at);
            // RB1: overlays of tasks this runtime no longer has go (a drop
            // lost at a shutdown leaves one), and (RB2, from RB1's review) of
            // tasks whose workspace a cleanup removed, as at startup. A task
            // whose cleanup can't be read is kept.
            match self.db.sessions() {
                Ok(sessions) => {
                    let known = sessions
                        .into_iter()
                        .filter(|s| s.project_id == project)
                        .filter(|s| {
                            !crate::workspace_cleanup_journal::fully_removed(&self.db.0, &s.id)
                                .unwrap_or(false)
                        })
                        .map(|s| s.id)
                        .collect();
                    self.codegraph.retain(&project, known);
                }
                Err(error) => diag!("codegraph: {project}: the tasks couldn't be read: {error:#}"),
            }
        }
        for delta in self.live.due(now) {
            self.codegraph.delta(&delta);
        }
        self.order_forecasts();
    }

    /// CO3: once a second, each project whose coordination revision moved, or
    /// whose last forecast is 30 s old while a task runs, is forecast again
    /// (the project's branch can move with no overlay changing).
    fn order_forecasts(&mut self) {
        if self
            .forecast_check
            .is_some_and(|at| at.elapsed() < Duration::from_secs(1))
        {
            return;
        }
        self.forecast_check = Some(Instant::now());
        let Value::Object(counts) = self.codegraph.coordination() else {
            return;
        };
        let mut sessions = None;
        for (project, value) in counts {
            let revision = value["revision"].as_u64().unwrap_or(0);
            let due = self
                .forecasted
                .get(&project)
                .is_none_or(|(r, at)| *r != revision || at.elapsed() >= Duration::from_secs(30));
            if !due {
                continue;
            }
            if sessions.is_none() {
                match self.db.sessions() {
                    Ok(all) => sessions = Some(all),
                    Err(error) => {
                        diag!("forecast: the tasks couldn't be read: {error:#}");
                        return;
                    }
                }
            }
            self.forecasted
                .insert(project.clone(), (revision, Instant::now()));
            let tasks: Vec<_> = sessions
                .iter()
                .flatten()
                .filter(|s| s.project_id == project && s.state == "running")
                .map(|s| crate::coordination::forecast::Task {
                    session: s.id.clone(),
                    workspace: PathBuf::from(&s.workspace),
                })
                .collect();
            if tasks.is_empty() {
                continue;
            }
            let identity = match crate::repository_identity::load_record(&self.db.0, &project) {
                Ok(identity) => identity,
                Err(error) => {
                    diag!("forecast: {project}: no repository identity: {error:#}");
                    continue;
                }
            };
            let project_dir =
                crate::architecture::jobs::project_directory(self.architecture.data(), &project);
            self.forecasts.order(crate::coordination::forecast::Order {
                project,
                revision,
                identity,
                project_dir,
                tasks,
            });
        }
    }
    /// A task whose workspace a cleanup removed: the code graph forgets it.
    fn forget_live_if_removed(&mut self, id: &str) {
        if crate::workspace_cleanup_journal::fully_removed(&self.db.0, id).unwrap_or(false) {
            if let Some(project) = self.live.drop_session(id) {
                self.codegraph.drop_session(&project, id);
            }
        }
    }
    fn flush_output(&mut self, id: &str) -> Result<()> {
        if let Some((bytes, _)) = self.pending_output.remove(id) {
            self.db.append_output(id, &bytes)?;
        }
        Ok(())
    }
    fn flush_all_output(&mut self) -> Result<()> {
        let ids: Vec<_> = self.pending_output.keys().cloned().collect();
        for id in ids {
            self.flush_output(&id)?;
        }
        Ok(())
    }
    /// Stores output that has waited `OUTPUT_BATCH_DELAY`; returns how long
    /// until the next batch is due.
    fn flush_due_output(&mut self) -> Result<Option<Duration>> {
        let due: Vec<_> = self
            .pending_output
            .iter()
            .filter(|(_, (_, since))| since.elapsed() >= OUTPUT_BATCH_DELAY)
            .map(|(id, _)| id.clone())
            .collect();
        for id in due {
            self.flush_output(&id)?;
        }
        Ok(self
            .pending_output
            .values()
            .map(|(_, since)| OUTPUT_BATCH_DELAY.saturating_sub(since.elapsed()))
            .min())
    }
    /// Whether `generation` is the supervisor this task runs now. An ended
    /// one can still be exiting (see `reap`) after the task was resumed.
    fn current(&self, id: &str, generation: u64) -> bool {
        self.runners
            .get(id)
            .is_some_and(|runner| !runner.preparing && runner.generation == generation)
    }
    /// Removes an ended task's runner without waiting for its supervisor on
    /// the control loop: `Runner::drop` waits up to 3 s for the process, whose
    /// exit joins its Git status sampler (a sample in progress is ended, SK2a
    /// review, so this is milliseconds), and meanwhile no other task's output
    /// or typing would move. Shutdown waits for these too (`shutdown_fallback`),
    /// so no supervisor outlives the runtime.
    fn reap(&mut self, id: &str) {
        self.busy.forget(id);
        if let Some(runner) = self.runners.remove(id) {
            self.reaping.retain(|reaper| !reaper.is_finished());
            self.reaping.push(std::thread::spawn(move || drop(runner)));
        }
    }
    fn fail(&mut self, id: &str, error: String) -> Result<()> {
        diag!("session {id}: failed: {error}");
        self.flush_output(id)?;
        self.reap(id);
        let mut session = self.db.session(id)?;
        session.state = "failed".into();
        session.error = Some(error);
        session.attention = true;
        self.db.save_session(&session)
    }
    fn shutdown(&mut self, messages: &mpsc::Receiver<Message>) -> Result<()> {
        self.architecture.shutdown();
        self.stop_git_writes();
        for job in self.inspections.values() {
            job.cancel();
        }
        let ids: Vec<_> = self.runners.keys().cloned().collect();
        for id in ids {
            let runner = self.runners.get_mut(&id).unwrap();
            let mut session = self.db.session(&id)?;
            if runner.preparing {
                self.runners.remove(&id);
                session.state = "interrupted".into();
                session.error = Some(
                    "Workspace preparation stopped during shutdown; any checkout is retained."
                        .into(),
                );
                session.attention = true;
            } else {
                session.state = "stopping".into();
                if let Some(input) = &runner.input {
                    let _ = input.try_send(Control::Stop);
                }
                // EOF also triggers the independent watchdog, even if output is blocked.
                runner.input.take();
            }
            self.db.save_session(&session)?;
        }
        let deadline = Instant::now() + Duration::from_secs(5);
        while !self.runners.is_empty() && Instant::now() < deadline {
            match messages.recv_timeout(Duration::from_millis(25)) {
                Ok(Message::Session(id, generation, event)) if self.current(&id, generation) => {
                    self.event(&id, event)?
                }
                Ok(Message::Lost(id, generation)) if self.current(&id, generation) => self.fail(
                    &id,
                    "Terminal disconnected during shutdown; workspace retained.".into(),
                )?,
                _ => {}
            }
        }
        self.shutdown_fallback()
    }
    fn shutdown_fallback(&mut self) -> Result<()> {
        self.flush_all_output()?;
        self.architecture.shutdown();
        self.stop_git_writes();
        for job in self.inspections.values() {
            job.cancel();
        }
        // Signal all children first, then reap. Workspaces are always retained.
        for runner in self.runners.values_mut() {
            if let Some(input) = &runner.input {
                let _ = input.try_send(Control::Stop);
            }
        }
        let ids: Vec<_> = self.runners.keys().cloned().collect();
        self.runners.clear();
        for reaper in self.reaping.drain(..) {
            let _ = reaper.join();
        }
        self.cancel_inspections();
        for id in ids {
            let mut session = self.db.session(&id)?;
            session.state = "interrupted".into();
            session.error =
                Some("Noon shut down; workspace retained. Launch a new session when ready.".into());
            session.attention = true;
            self.db.save_session(&session)?;
        }
        Ok(())
    }
    fn cancel_inspections(&mut self) {
        for job in self.inspections.values() {
            job.cancel();
        }
        for job in self.inspections.values() {
            job.drain_commands();
        }
        self.inspections.clear();
        self.reconciling.clear();
    }
    fn import_legacy(&mut self, value: &Value) -> Result<Value> {
        #[derive(Deserialize)]
        struct Project {
            id: String,
            name: String,
            path: String,
        }
        #[derive(Deserialize)]
        struct Draft {
            id: String,
            project_id: String,
            title: String,
            provider: String,
            created_at: i64,
        }
        #[derive(Deserialize)]
        struct Import {
            projects: Vec<Project>,
            drafts: Vec<Draft>,
        }
        let p: Import = serde_json::from_value(value.clone())?;
        let done: bool = self.db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM metadata WHERE key='legacy_v1')",
            [],
            |r| r.get(0),
        )?;
        if done {
            return Ok(json!({"imported":false}));
        }
        let tx = self.db.0.unchecked_transaction()?;
        let mut ids = HashMap::new();
        for project in p.projects {
            let (root, common) = workspace::identify(&project.path).with_context(|| {
                format!(
                    "Legacy project '{}' needs a valid Git repository. Preferences are retained.",
                    project.name
                )
            })?;
            uuid::Uuid::parse_str(&project.id)?;
            tx.execute("INSERT INTO projects(id,name,path,common_dir) VALUES(?1,?2,?3,?4) ON CONFLICT(common_dir) DO NOTHING",params![project.id,project.name,root.to_string_lossy(),common.to_string_lossy()])?;
            let actual: String = tx.query_row(
                "SELECT id FROM projects WHERE common_dir=?1",
                [common.to_string_lossy()],
                |r| r.get(0),
            )?;
            ids.insert(project.id, actual);
        }
        for draft in p.drafts {
            let actual = ids
                .get(&draft.project_id)
                .context("legacy draft references a missing project; preferences retained")?;
            tx.execute("INSERT OR IGNORE INTO drafts(id,project_id,title,provider,created_at) VALUES(?1,?2,?3,?4,?5)",params![draft.id,actual,draft.title,draft.provider,draft.created_at])?;
        }
        tx.execute(
            "INSERT INTO metadata(key,value) VALUES('legacy_v1','complete')",
            [],
        )?;
        tx.commit()?;
        Ok(json!({"imported":true}))
    }
}
impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.shutdown_fallback();
    }
}
fn field<'a>(value: &'a Value, key: &str) -> Result<&'a str> {
    value[key]
        .as_str()
        .with_context(|| format!("missing {key}"))
}
fn control_writer(input: &mut ChildStdin, rx: mpsc::Receiver<Control>) {
    while let Ok(control) = rx.recv() {
        if writeln!(input, "{}", serde_json::to_string(&control).unwrap()).is_err() {
            break;
        }
    }
}
fn executable(path: &Path) -> bool {
    path.metadata()
        .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}
/// What Atlas needs from the Mac, checked without side effects: Apple's Git from
/// the Command Line Tools, and the installed agents.
fn tools_check() -> Value {
    // RG1: the login environment first, so no probe's deadline runs meanwhile.
    crate::login_env::environment();
    json!({"git": git_check(), "providers": providers()})
}

fn git_check() -> Value {
    let deadline = || Instant::now() + Duration::from_secs(2);
    // Without the Command Line Tools, `/usr/bin/git` is a shim that offers to
    // install them; `xcode-select -p` reports the developer folder and never prompts.
    // A developer folder left behind (for example by a macOS upgrade) has no Git.
    let developer = crate::codex::probe(Path::new("/usr/bin/xcode-select"), &["-p"], deadline());
    if !developer.is_some_and(|d| Path::new(d.trim()).join("usr/bin/git").is_file()) {
        return json!({"available": false, "reason": "command_line_tools_missing"});
    }
    match crate::codex::probe(Path::new("/usr/bin/git"), &["--version"], deadline()) {
        Some(version) => json!({"available": true, "version": version.trim()}),
        // For example, an Xcode whose license was never accepted.
        None => json!({"available": false, "reason": "git_unusable"}),
    }
}

/// Where agents are installed, beyond PATH: an app opened from Finder gets only
/// the system PATH, so the usual per-user and package-manager folders are added.
fn search_paths() -> Vec<PathBuf> {
    let mut paths: Vec<PathBuf> = std::env::split_paths(&crate::login_env::path())
        .filter(|p| p.is_absolute())
        .collect();
    if let Some(home) = std::env::var_os("HOME") {
        let home = PathBuf::from(home);
        paths.extend(
            [
                ".local/bin",
                ".cargo/bin",
                ".npm-global/bin",
                ".volta/bin",
                ".bun/bin",
            ]
            .map(|p| home.join(p)),
        );
        // nvm keeps one folder per Node version; the newest first.
        let mut versions: Vec<(Vec<u64>, PathBuf)> =
            std::fs::read_dir(home.join(".nvm/versions/node"))
                .into_iter()
                .flatten()
                .flatten()
                .filter_map(|entry| {
                    let name = entry.file_name().into_string().ok()?;
                    let number = name
                        .strip_prefix('v')?
                        .split('.')
                        .map(|part| part.parse().ok())
                        .collect::<Option<Vec<u64>>>()?;
                    Some((number, entry.path().join("bin")))
                })
                .collect();
        versions.sort_by(|a, b| b.0.cmp(&a.0));
        paths.extend(versions.into_iter().take(16).map(|(_, path)| path));
    }
    paths.extend([
        PathBuf::from("/opt/homebrew/bin"),
        PathBuf::from("/usr/local/bin"),
        PathBuf::from("/opt/local/bin"),
        PathBuf::from("/usr/bin"),
        PathBuf::from("/bin"),
    ]);
    paths
}

/// Why a found agent can't run from Atlas: its launcher is a script whose
/// interpreter (`#!/usr/bin/env node`) is not on the PATH Atlas runs agents with,
/// which sessions inherit. Reads only the first line.
fn interpreter_problem(name: &str, program: &Path) -> Option<String> {
    use std::io::Read;
    let mut head = [0u8; 256];
    let n = std::fs::File::open(program)
        .and_then(|mut f| f.read(&mut head))
        .ok()?;
    let line = head[..n].split(|b| *b == b'\n').next()?;
    let line = std::str::from_utf8(line.strip_prefix(b"#!")?).ok()?;
    let mut words = line.split_whitespace();
    let first = words.next()?;
    let interpreter = if first.ends_with("/env") {
        words.find(|w| !w.starts_with('-') && !w.contains('='))?
    } else {
        first
    };
    let found = if interpreter.contains('/') {
        executable(Path::new(interpreter))
    } else {
        std::env::split_paths(&crate::login_env::path())
            .any(|dir| executable(&dir.join(interpreter)))
    };
    (!found).then(|| {
        format!("{name} was found at {}, but it needs {interpreter}, which Noon can’t find. Install {interpreter} (for example with Homebrew), or install {name} with its own installer, then click Rescan.", program.display())
    })
}

fn providers() -> Vec<Value> {
    let paths = search_paths();
    [("Claude Code","claude"),("Codex","codex"),("Gemini CLI","gemini"),("OpenCode","opencode"),("Shell","zsh")].iter().map(|(name,bin)|{
        let path=paths.iter().map(|p|p.join(bin)).find(|p|executable(p));
        let mut problem = path.as_deref().and_then(|p| interpreter_problem(name, p));
        let codex = *name == "Codex" && path.as_ref().is_some_and(|p| crate::codex::supported(p));
        let terminal = (*name == "Codex" && !codex).then(|| path.as_deref().map(crate::codex::terminal_check)).flatten();
        let codex_terminal = codex || terminal.as_ref().is_some_and(|check| check.is_ok());
        let observed = (*name == "Claude Code" && path.is_some()) || codex;
        let mut capabilities = vec!["terminal","input","resize","interrupt"];
        if observed { capabilities.extend(["initial_prompt","observed_attention"]); }
        if codex_terminal { capabilities.push("codex_terminal_v1"); if !observed { capabilities.push("initial_prompt"); } }
        if codex { capabilities.extend(["codex_hooks_v1","observed_tools","hook_trust_required"]); }
        if let (None, Some(Err(refusal))) = (&problem, &terminal) {
            problem = Some(refusal.message());
        }
        json!({"name":name,"program":path,"capabilities":capabilities,"structured_attention":observed && problem.is_none(),"resume":false,"problem":problem})
    }).collect()
}
pub fn run() -> Result<()> {
    let args: Vec<_> = std::env::args().collect();
    if args.len() != 4 || args[2] != "--data-dir" {
        bail!("serve requires --data-dir PATH");
    }
    let dir = PathBuf::from(&args[3]);
    if !dir.is_absolute() {
        bail!("data directory must be absolute");
    }
    std::fs::create_dir_all(&dir)?;
    std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700))?;
    let dir = dir.canonicalize()?;
    let owner = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(dir.join("runtime.lock"))?;
    if unsafe { libc::flock(owner.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        bail!("another Noon runtime owns this data directory");
    }
    diag!(
        "atlas-runtime {} serving, process {}",
        env!("CARGO_PKG_VERSION"),
        std::process::id()
    );
    // Keep lock inode and descriptor until every managed child has stopped.
    let _owner: File = owner;
    let db = Database::open(&dir.join("atlas.sqlite3"))?;
    // Capture once while this runtime owns the live connection. A missing or
    // unsafe file only disables explicit recovery; terminal controls remain.
    let reconciliation_database =
        crate::workspace_reconciliation::DatabaseFiles::capture(&db.0, &dir)
            .map_err(|error| format!("{error:#}"));
    std::fs::create_dir_all(dir.join("workspaces"))?;
    // RG1: the login shell's environment for agents, read meanwhile.
    crate::login_env::start();
    // Observer folders of supervisors that were killed or crashed.
    crate::private_tmp::sweep();
    unsafe {
        libc::signal(libc::SIGTERM, terminate as *const () as usize);
        libc::signal(libc::SIGINT, terminate as *const () as usize);
    }
    let disconnected = Arc::new(AtomicBool::new(false));
    let closed = Arc::clone(&disconnected);
    let (tx, rx) = mpsc::sync_channel(256);
    let input_tx = tx.clone();
    std::thread::spawn(move || {
        let mut reader = BufReader::new(std::io::stdin());
        // The app's requests: up to 4 MiB (`frames_v2`); a larger frame ends
        // the connection before anything in it is acted on.
        while let Ok(Some(frame)) =
            protocol::read_frame_limited(&mut reader, protocol::REQUEST_FRAME)
        {
            let message = match serde_json::from_slice::<Request>(&frame) {
                Ok(request) => Message::Request(request),
                Err(error) => Message::Invalid(error.to_string()),
            };
            if input_tx.send(message).is_err() {
                break;
            }
        }
        closed.store(true, Ordering::SeqCst);
    });
    let (responses, output) = mpsc::sync_channel::<Response>(16);
    let broken = Arc::clone(&disconnected);
    let writer_thread = std::thread::spawn(move || {
        let mut writer = std::io::stdout().lock();
        while let Ok(response) = output.recv() {
            if serde_json::to_writer(&mut writer, &response).is_err()
                || writeln!(writer).is_err()
                || writer.flush().is_err()
            {
                broken.store(true, Ordering::SeqCst);
                break;
            }
        }
    });
    let dir_for_architecture = dir.clone();
    let tx_for_architecture = tx.clone();
    let tx_for_codegraph = tx.clone();
    let mut server = Server {
        db,
        reconciliation_database,
        graph_index: Arc::new(crate::graph_index::GraphIndex::new(&dir)),
        dir,
        runners: HashMap::new(),
        reaping: Vec::new(),
        tx,
        inspections: HashMap::new(),
        next_inspection: 0,
        reconciling: HashMap::new(),
        merging: false,
        git_writes: HashMap::new(),
        file_writes: HashMap::new(),
        repository_operations: HashMap::new(),
        stop_deadline: None,
        pending_output: HashMap::new(),
        architecture: crate::architecture::jobs::Jobs::new(&dir_for_architecture, {
            let tx = tx_for_architecture;
            move |completion| {
                let _ = tx.send(Message::Architecture(completion));
            }
        }),
        codegraph: crate::codegraph::indexer::Indexer::new(&dir_for_architecture, {
            let tx = tx_for_codegraph;
            move |event| {
                let _ = tx.send(Message::Codegraph(event));
            }
        }),
        live: Default::default(),
        busy: Default::default(),
        forecasts: crate::coordination::forecast::Forecasts::new(),
        forecasted: HashMap::new(),
        forecast_check: None,
    };
    // LM4 review: the tasks whose workspace remains are followed as ended (their
    // user's saves, Git panel writes and new bases reach the code graph).
    for session in server.db.sessions()? {
        if !crate::workspace_cleanup_journal::fully_removed(&server.db.0, &session.id)
            .unwrap_or(false)
        {
            server.live.retain(
                &session.id,
                &session.project_id,
                PathBuf::from(&session.workspace),
            );
        }
    }
    // Map folders of removed projects, and settings no version reads (CL4).
    let visible: std::collections::BTreeSet<String> = server
        .db
        .0
        .prepare("SELECT id FROM projects WHERE NOT EXISTS(SELECT 1 FROM metadata WHERE key='removed_project:' || projects.id)")?
        .query_map([], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    crate::architecture::jobs::sweep(&server.dir, &visible);
    // Publications from earlier runs come back off the control loop.
    server.architecture.restore();
    // GP3: updates a previous runtime left (it exited during a pull's merge
    // or a switch) are reported.
    server.restore_repository_operations();
    // Classify merges left unfinished by a previous runtime before accepting new ones.
    let pending = crate::merge::pending(&server.db.0)?;
    if !pending.is_empty() {
        let mut rows = vec![];
        for row in pending {
            let common: String = server.db.0.query_row(
                "SELECT common_dir FROM projects WHERE id=?1",
                [row["project_id"].as_str().unwrap_or_default()],
                |r| r.get(0),
            )?;
            rows.push((row, PathBuf::from(common)));
        }
        let database = server.dir.join("atlas.sqlite3");
        let tx = server.tx.clone();
        server.merging = true;
        std::thread::spawn(move || {
            crate::merge::recover(&database, rows);
            let _ = tx.send(Message::Merged);
        });
    }
    let mut wait = Duration::from_millis(50);
    while !disconnected.load(Ordering::SeqCst) && !TERMINATING.load(Ordering::SeqCst) {
        match rx.recv_timeout(wait) {
            Ok(Message::Request(request)) => {
                if matches!(
                    request.method.as_str(),
                    "session.changes"
                        | "session.workspace.inspect"
                        | "session.workspace.cleanup.preview"
                        | "session.workspace.cleanup.commit"
                        | "session.workspace.cleanup.finish"
                        | "session.workspace.reconcile"
                        | "session.workspace.adopt"
                        | "session.workspace.record_incomplete"
                        | "session.diff"
                        | "session.integration.preflight"
                        | "project.architecture.evidence"
                        | "project.graph"
                        | "project.graph.files"
                        | "project.graph.evidence"
                        | "files.list"
                        | "files.read"
                        | "files.find"
                        | "files.highlight"
                        | "project.architecture.files"
                        | "project.map.files"
                        | "project.map.live"
                        | "project.map.live_edges"
                        | "project.coordination.read"
                        | "session.footprint"
                        | "project.map.symbols"
                        | "session.symbol_changes"
                        | "project.map.edges"
                        | "project.map.edge_summary"
                        | "project.map.communities"
                        | "project.map.file_edges"
                        | "project.repository.status"
                ) {
                    if let Err(error) = server.inspect(&request) {
                        responses.try_send(Response::new(request.id, Err(error)))?;
                    }
                } else if request.method == "project.repository.operate" {
                    match server.repository_operate(&request) {
                        Ok(None) => {}
                        result => responses.try_send(Response::new(
                            request.id,
                            result.map(|reply| reply.unwrap_or_default()),
                        ))?,
                    }
                } else if request.method == "files.write" {
                    match server.file_write(&request) {
                        Ok(None) => {}
                        result => responses.try_send(Response::new(
                            request.id,
                            result.map(|reply| reply.unwrap_or_default()),
                        ))?,
                    }
                } else if request.method.starts_with("session.git.") {
                    match server.git_write(&request) {
                        Ok(None) => {}
                        result => responses.try_send(Response::new(
                            request.id,
                            result.map(|reply| reply.unwrap_or_default()),
                        ))?,
                    }
                } else if request.method == "shutdown" && request.version == 1 {
                    server.shutdown(&rx)?;
                    responses.try_send(Response::new(request.id, Ok(json!({"stopped":true}))))?;
                    break;
                } else {
                    let response = Response::new(request.id.clone(), server.handle(&request));
                    responses
                        .try_send(response)
                        .context("client is not consuming responses; shutting down")?;
                }
            }
            Ok(Message::Invalid(error)) => {
                responses.try_send(Response::new(
                    String::new(),
                    Err(anyhow::anyhow!("invalid request: {error}")),
                ))?;
            }
            Ok(Message::Merged) => server.merging = false,
            Ok(Message::GitWrite(id, response)) => {
                if let Some(write) = server.git_writes.remove(&id) {
                    let _ = write.thread.join();
                }
                // LM4 review: a Git panel write in the task (no observer reports
                // it once the task has ended): its worktree is listed again.
                server.live.relist(&id, Instant::now(), protocol::now());
                responses
                    .try_send(response)
                    .context("client is not consuming responses; shutting down")?;
            }
            Ok(Message::FileWrite(key, response)) => {
                if let Some(write) = server.file_writes.remove(&key) {
                    let _ = write.thread.join();
                }
                responses
                    .try_send(response)
                    .context("client is not consuming responses; shutting down")?;
            }
            Ok(Message::OwnWrite(session, file_id, until, ack)) => {
                // LM4: the user's save in a task (its watcher keeps it to itself).
                server
                    .live
                    .written(&session, &file_id, Instant::now(), protocol::now());
                server.own_write(&session, file_id, until);
                let _ = ack.try_send(());
            }
            Ok(Message::Repository(_, Some(response))) => {
                responses
                    .try_send(response)
                    .context("client is not consuming responses; shutting down")?;
            }
            Ok(Message::Repository(project, None)) => {
                if let Some(operation) = server.repository_operations.get_mut(&project) {
                    if let Some(thread) = operation.thread.take() {
                        let _ = thread.join();
                    }
                }
            }
            Ok(Message::Architecture(completion)) => server.architecture.complete(completion),
            Ok(Message::Codegraph(event)) => server.codegraph.event(event),
            Ok(Message::Inspection(key, response)) => {
                // LM4 review: a cleanup that removed a task's workspace drops it.
                if let Some(id) = server.reconciling.remove(&key) {
                    server.forget_live_if_removed(&id);
                }
                if let Some(job) = server.inspections.remove(&key) {
                    job.finish();
                }
                responses
                    .try_send(response)
                    .context("client is not consuming review responses")?;
            }
            Ok(Message::WorkspaceWaiting(id)) => {
                if let Some(runner) = server
                    .runners
                    .get_mut(&id)
                    .filter(|r| r.preparing && !r.locked)
                {
                    runner.waiting = true;
                }
            }
            Ok(Message::WorkspaceLocked(id)) => {
                if let Some(runner) = server.runners.get_mut(&id).filter(|r| r.preparing) {
                    runner.since = Instant::now();
                    runner.locked = true;
                    runner.waiting = false;
                }
            }
            Ok(Message::Workspace(id, diagnostic)) => {
                if server.runners.get(&id).is_some_and(|r| r.preparing) {
                    let runner = server.runners.get_mut(&id).unwrap();
                    let status = runner.child.wait()?;
                    // Mark reaped to prevent Drop from signalling a reused worker PID.
                    runner.preparing = false;
                    let identity = runner.repository_identity.clone();
                    let owner_intent = runner.owner_intent.clone();
                    server.runners.remove(&id);
                    if status.success() {
                        if let Err(error) = diagnostic.and_then(|worktree| {
                            server.launch(&id, identity, worktree, owner_intent)
                        }) {
                            server.fail(&id, format!("{error:#}"))?;
                        }
                    } else {
                        server.fail(
                            &id,
                            diagnostic
                                .err()
                                .map(|e| format!("{e:#}"))
                                .unwrap_or_else(|| format!("workspace creation failed: {status}")),
                        )?;
                    }
                }
            }
            Ok(Message::Session(id, generation, event)) => {
                if server.current(&id, generation) {
                    server.event(&id, event)?
                }
            }
            Ok(Message::Lost(id, generation)) => {
                if server.current(&id, generation) {
                    diag!("session {id}: its terminal supervisor disconnected");
                    let session = server.db.session(&id)?;
                    let error = (session.state == "preparing").then_some(session.error).flatten().unwrap_or_else(|| "Terminal supervisor disconnected before reporting an exit. Workspace retained.".into());
                    server.fail(&id, error)?;
                }
            }
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
            Err(mpsc::RecvTimeoutError::Timeout) => {}
        }
        wait = server
            .flush_due_output()?
            .map_or(Duration::from_millis(50), |due| {
                due.clamp(Duration::from_millis(1), Duration::from_millis(50))
            });
        server.architecture.tick();
        // LM2: the code graph follows each project's newest full map, and its
        // base work pauses while a map is being made.
        server.codegraph.follow(server.architecture.bases());
        server.codegraph.tick(server.architecture.is_busy());
        server.dispatch_live();
        // SK2b: 45 s for the checkout once its lock is held; a task still
        // waiting its turn behind other checkouts has the queue's limit.
        let timed_out: Vec<_> = server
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
            server.fail(
                &id,
                if locked {
                    "Workspace preparation exceeded 45 seconds. Any created checkout is retained."
                } else {
                    "Workspace preparation waited more than 10 minutes for the project's lock (other tasks' workspaces, a merge or a cleanup). Any created checkout is retained."
                }
                .into(),
            )?;
        }
    }
    server.shutdown(&rx)?;
    // Wait for queued final responses to flush before process exit.
    drop(responses);
    let flush_deadline = Instant::now() + Duration::from_secs(1);
    while !writer_thread.is_finished() && Instant::now() < flush_deadline {
        std::thread::sleep(Duration::from_millis(5));
    }
    Ok(())
}

#[cfg(test)]
mod tools_tests {
    use super::*;

    #[test]
    fn a_launcher_whose_interpreter_is_missing_is_reported() {
        let dir = std::env::temp_dir().join(format!("atlas-interpreter-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let write = |name: &str, text: &[u8]| {
            let path = dir.join(name);
            std::fs::write(&path, text).unwrap();
            path
        };
        let missing = write(
            "missing",
            b"#!/usr/bin/env atlas-no-such-interpreter\nconsole.log(1)\n",
        );
        let problem = interpreter_problem("Claude Code", &missing).unwrap();
        assert!(
            problem.contains("atlas-no-such-interpreter") && problem.contains("Rescan"),
            "{problem}"
        );
        assert!(interpreter_problem("X", &write("absolute", b"#!/bin/sh\necho\n")).is_none());
        assert!(
            interpreter_problem("X", &write("flags", b"#!/usr/bin/env -S sh -e\necho\n")).is_none()
        );
        assert!(
            interpreter_problem("X", &write("assign", b"#!/usr/bin/env FOO=1 sh\necho\n"))
                .is_none()
        );
        assert!(interpreter_problem("X", &write("gone", b"#!/opt/atlas-nowhere/node\n")).is_some());
        assert!(interpreter_problem("X", &write("binary", b"\xcf\xfa\xed\xfe\x0c\x00")).is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
