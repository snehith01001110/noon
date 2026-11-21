use crate::{database::Session, protocol::read_frame};
use anyhow::{bail, Context, Result};
use base64::Engine;
use portable_pty::{native_pty_system, CommandBuilder, PtySize};
use serde::{Deserialize, Serialize};
use std::{
    fs::File,
    io::{BufReader, Write},
    os::fd::{AsRawFd, FromRawFd},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc, Mutex,
    },
    time::{Duration, Instant},
};
/// The most terminal output one event carries: under the 64 KiB frame limit
/// once base64 and JSON are added.
const MERGED_OUTPUT: usize = 32 * 1024;
/// TP4: the main loop's longest wait, and how long output waits for more.
const PASS: Duration = Duration::from_millis(10);
const MERGE: Duration = Duration::from_millis(4);

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Control {
    Input {
        data: String,
    },
    Resize {
        rows: u16,
        cols: u16,
    },
    Interrupt,
    Stop,
    /// ED0: the user saves this file (`path`: the id, base64 of its raw path
    /// in the workspace) now; its first edit before `until` (ms since the
    /// epoch) is the user's, not the agent's.
    OwnWrite {
        path: String,
        until: i64,
    },
    /// OG3: Noon's own Git write in the workspace runs until `until` (ms since the
    /// epoch; its deadline when it starts, its settle when it ends): what it writes
    /// isn't the agent's.
    GitWriting {
        until: i64,
    },
    /// PL3: after a failed setup, run its command again, or start the agent anyway.
    SetupRetry,
    SetupSkip,
}
mod events;
pub use events::Event;
// TP4: the PTY's reader and the wake that ends the main loop's wait.
mod terminal;
use terminal::terminal_output;

struct ChildState {
    child: Box<dyn portable_pty::Child + Send + Sync>,
    exit_code: Option<u32>,
}
struct OwnedChild {
    state: Arc<Mutex<ChildState>>,
    pid: i32,
    terminal: Arc<File>,
}
impl OwnedChild {
    fn signal(&self, signal: i32) {
        // This PID is an owned child; reaping and signaling share the same lock.
        signal_owned(self.pid, self.terminal.as_raw_fd(), &self.state, signal);
    }
    fn exited(&self) -> Result<bool> {
        let state = self.state.lock().unwrap();
        if state.exit_code.is_some() {
            return Ok(true);
        }
        let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
        let result = unsafe {
            libc::waitid(
                libc::P_PID,
                self.pid as libc::id_t,
                &mut info,
                libc::WEXITED | libc::WNOHANG | libc::WNOWAIT,
            )
        };
        if result != 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        Ok(unsafe { info.si_pid() } != 0)
    }
    fn reap(&mut self) -> Result<u32> {
        let mut state = self.state.lock().unwrap();
        if let Some(code) = state.exit_code {
            return Ok(code);
        }
        // Kill group members before reaping the leader, preventing PID reuse races.
        signal_unreaped(self.pid, self.terminal.as_raw_fd(), libc::SIGKILL);
        let code = state.child.wait()?.exit_code();
        state.exit_code = Some(code);
        Ok(code)
    }
}
impl Drop for OwnedChild {
    fn drop(&mut self) {
        // Error unwinding cannot deliver remaining bytes. A bounded discard/reap
        // prevents Darwin exit-drain from waiting on a dropped output receiver.
        if reap_undeliverable(self.pid, &self.terminal, &self.state).is_err() {
            // Error reporting can itself block on the undeliverable stdout.
            // Release every descriptor even when the control pipe stays open.
            crate::private_tmp::exit(1);
        }
    }
}

fn reap_undeliverable(pid: i32, terminal: &File, state: &Mutex<ChildState>) -> Result<()> {
    let deadline = Instant::now() + Duration::from_millis(500);
    loop {
        {
            let mut state = state.lock().unwrap();
            if state.exit_code.is_some() {
                return Ok(());
            }
            // Serialize kill, discard and exact-child reaping. Repeated discard
            // covers bytes queued while the first kill is still being delivered.
            signal_unreaped(pid, terminal.as_raw_fd(), libc::SIGKILL);
            discard_pending_output(terminal);
            match state.child.try_wait() {
                Ok(Some(status)) => {
                    state.exit_code = Some(status.exit_code());
                    return Ok(());
                }
                Ok(None) => {}
                Err(error) if error.kind() == std::io::ErrorKind::Interrupted => {}
                Err(error) => return Err(error.into()),
            }
        }
        if Instant::now() >= deadline {
            bail!("Owned terminal child did not finish after bounded shutdown");
        }
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn duplicate_terminal(fd: i32) -> Result<File> {
    let duplicate = unsafe { libc::fcntl(fd, libc::F_DUPFD_CLOEXEC, 0) };
    if duplicate < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(unsafe { File::from_raw_fd(duplicate) })
}

fn discard_pending_output(terminal: &File) {
    // Only parent loss/error cleanup calls this; normal exits preserve queued
    // output. The owned descriptor cannot refer to a subsequently reused TTY.
    unsafe {
        libc::tcflush(terminal.as_raw_fd(), libc::TCIOFLUSH);
    }
}
/// The running agent, for the parent-death watchdog.
struct Watched {
    pid: i32,
    terminal: Arc<File>,
    state: Arc<Mutex<ChildState>>,
}

impl Watched {
    /// Independent of stdout: backpressure must not defeat parent-death cleanup.
    fn parent_gone(self) {
        signal_owned(
            self.pid,
            self.terminal.as_raw_fd(),
            &self.state,
            libc::SIGTERM,
        );
        std::thread::sleep(Duration::from_millis(750));
        // Reap independently of stdout: a dead but unreaped leader would remain
        // while the main thread is blocked delivering output to a missing parent.
        if reap_undeliverable(self.pid, &self.terminal, &self.state).is_err() {
            // Delivery is impossible and bounded exact-child cleanup failed.
            // Exit this supervisor to release all PTY descriptors, including
            // reader/writer threads blocked behind undeliverable queues.
            crate::private_tmp::exit(1);
        }
    }
}

fn signal_owned(pid: i32, terminal_fd: i32, state: &Mutex<ChildState>, signal: i32) {
    let state = state.lock().unwrap();
    if state.exit_code.is_none() {
        signal_unreaped(pid, terminal_fd, signal);
    }
}
fn signal_unreaped(pid: i32, terminal_fd: i32, signal: i32) {
    unsafe {
        let foreground = libc::tcgetpgrp(terminal_fd);
        if foreground > 0 && libc::getsid(foreground) == pid {
            libc::kill(-foreground, signal);
        }
        libc::kill(-pid, signal);
        libc::kill(pid, signal);
    }
}
fn emit(event: Event) -> Result<()> {
    let mut out = std::io::stdout().lock();
    serde_json::to_writer(&mut out, &event)?;
    writeln!(out)?;
    out.flush()?;
    Ok(())
}

enum Observer {
    Claude(crate::provider::ClaudeObserver),
    Codex(crate::codex::Observer),
}
impl Observer {
    fn args(&self, prompt: &str) -> Result<Vec<String>> {
        match self {
            Self::Claude(o) => Ok(o.args(prompt)),
            Self::Codex(o) => o.args(prompt),
        }
    }
    fn poll(&mut self) -> Vec<crate::provider::Update> {
        match self {
            Self::Claude(o) => o.poll(),
            Self::Codex(o) => o.poll(),
        }
    }
}
pub fn run() -> Result<()> {
    let result = run_owned();
    if let Err(error) = &result {
        let _ = emit(Event::Error {
            message: format!("{error:#}. Workspace retained."),
        });
    }
    result
}
fn run_owned() -> Result<()> {
    let mut input = BufReader::new(std::io::stdin());
    let first =
        crate::protocol::read_frame_limited(&mut input, crate::protocol::SPECIFICATION_FRAME)?
            .context("missing session specification")?;
    let session: Session = serde_json::from_slice(&first)?;
    let spec: serde_json::Value = serde_json::from_slice(&first)?;
    let identity: crate::repository_identity::Repository =
        serde_json::from_value(spec["repository_identity"].clone())?;
    let worktree: crate::repository_identity::Worktree =
        serde_json::from_value(spec["worktree_identity"].clone())?;
    if !worktree.agrees(
        std::path::Path::new(&session.workspace),
        &format!("refs/heads/{}", session.branch),
    ) {
        anyhow::bail!("Session specification contradicts frozen worktree identity");
    }
    // PL2: the repository and the workspace are checked under the project's lock
    // below (`locked_unless` checks the repository before it takes the lock, then
    // `validate_locked`), not also before it: nothing is written before then.
    // SK2b: the control pipe is read from here on, so a Stop while the task
    // waits its turn for the project's lock (behind other tasks' checkouts, up
    // to `PREPARATION_LOCK_WAIT`) is seen, and its agent never starts. The
    // parent-death watchdog learns the agent once it runs (`watched`).
    let (control_tx, control_rx) = mpsc::sync_channel(32);
    let (wake, woken) = terminal::Wake::new();
    let disconnected = Arc::new(AtomicBool::new(false));
    let watched: Arc<Mutex<Option<Watched>>> = Arc::new(Mutex::new(None));
    {
        let closed = Arc::clone(&disconnected);
        let watched = Arc::clone(&watched);
        let wake = wake.clone();
        std::thread::spawn(move || {
            while let Ok(Some(frame)) = read_frame(&mut input) {
                match serde_json::from_slice::<Control>(&frame) {
                    // SK2b review: waits for room rather than calling a full
                    // queue a closed pipe; the runtime's own queue to this pipe
                    // refuses what doesn't fit.
                    Ok(value) => {
                        if control_tx.send(value).is_err() {
                            break;
                        }
                        wake.wake();
                    }
                    Err(_) => break,
                }
            }
            // Under the lock, so the agent's start can't slip between them.
            let agent = {
                let mut agent = watched.lock().unwrap_or_else(|e| e.into_inner());
                closed.store(true, Ordering::SeqCst);
                agent.take()
            };
            if let Some(agent) = agent {
                agent.parent_gone();
            }
        });
    }
    // What arrived before the agent runs: a resize or an expected write, kept
    // for it; input or an interrupt typed before there was an agent, dropped
    // (an old Ctrl-C would end a resumed one as it starts).
    let early = std::cell::RefCell::new(std::collections::VecDeque::new());
    let stopped = std::cell::Cell::new(false);
    // PL3: the answer to a failed setup.
    let setup_choice = std::cell::Cell::new(None);
    let stop = || {
        while let Ok(control) = control_rx.try_recv() {
            match control {
                Control::Stop => stopped.set(true),
                // The last size is the one that counts.
                Control::Resize { .. } => {
                    let mut early = early.borrow_mut();
                    early.retain(|c| !matches!(c, Control::Resize { .. }));
                    early.push_back(control);
                }
                Control::OwnWrite { .. } | Control::GitWriting { .. } => {
                    early.borrow_mut().push_back(control)
                }
                Control::SetupRetry => setup_choice.set(Some(crate::setup_run::Choice::RunAgain)),
                Control::SetupSkip => setup_choice.set(Some(crate::setup_run::Choice::StartAnyway)),
                _ => {}
            }
        }
        stopped.get() || disconnected.load(Ordering::SeqCst)
    };
    // Stopped before its agent ran: it is over. Only a Stop the runtime sent
    // says `Exited` (the task is `stopping`); a closed pipe just ends here (the
    // runtime, if alive, sees the supervisor gone).
    let before_launch = || -> Result<()> {
        if stopped.get() {
            emit(Event::Exited { code: 0 })?;
        }
        Ok(())
    };
    // PL3: a new task's setup (files brought along, then its project's command)
    // before the agent, and before the launch lock: a long install never holds
    // the project's lock. A resumed task's workspace is already set up.
    let setup_began = std::time::Instant::now();
    if spec["resume"].as_bool() != Some(true) {
        let steps: Vec<crate::setup_run::Step> =
            serde_json::from_value(spec["setups"].clone()).unwrap_or_default();
        match crate::setup_run::run(
            &steps,
            spec["data_dir"].as_str().map(std::path::Path::new),
            &spec["login_environment"],
            &stop,
            &setup_choice,
            &emit,
        )? {
            crate::setup_run::Outcome::Stopped => return before_launch(),
            crate::setup_run::Outcome::Done => {}
        }
    }
    let setup_ms = setup_began.elapsed().as_secs_f64() * 1000.0;
    // PL1: the supervisor's phases, timed from here.
    let lock_began = std::time::Instant::now();
    // At once when it's free; otherwise the runtime is told it waits its turn.
    let immediate = match identity.locked_unless(std::time::Duration::from_millis(1), stop) {
        Ok(lock) => Some(Ok(lock)),
        Err(error)
            if matches!(
                error.downcast_ref::<iso_code::WorktreeError>(),
                Some(iso_code::WorktreeError::StateLockContention { .. })
            ) =>
        {
            emit(Event::Waiting)?;
            None
        }
        Err(error) => Some(Err(error)),
    };
    let launch_lock = match immediate.unwrap_or_else(|| {
        identity.locked_unless(crate::repository_identity::PREPARATION_LOCK_WAIT, stop)
    }) {
        Ok(lock) => lock,
        Err(error) if error.to_string() == crate::repository_identity::STOPPED_WAITING => {
            return before_launch();
        }
        Err(error) => {
            return Err(match error.downcast_ref::<iso_code::WorktreeError>() {
                Some(iso_code::WorktreeError::StateLockContention { .. }) => {
                    anyhow::anyhow!(crate::repository_identity::WAITED_TOO_LONG)
                }
                _ => error,
            })
        }
    };
    let locked_at = std::time::Instant::now();
    worktree.validate_locked(&identity)?;
    let owner_record: iso_code::restricted::OwnerRecord =
        serde_json::from_value(spec["atlas_owner_record"].clone())?;
    if owner_record.intent.session_id != session.id
        || owner_record.intent.project_id != session.project_id
        || owner_record.intent.path != std::path::Path::new(&session.workspace)
        || owner_record.intent.branch != session.branch
        || Some(&owner_record.base_commit) != session.base_commit.as_ref()
        // The same directories (RID1: a device number can change after a restart).
        || !identity.agrees(&owner_record.intent.root, &owner_record.intent.common)
        || iso_code::restricted::created_owner(&owner_record.intent)? != owner_record
    {
        anyhow::bail!("Session specification contradicts frozen retained Noon ownership");
    }
    let mut git_observer = spec["git_common_dir"].as_str().and_then(|common| {
        crate::git_activity::Observer::new(
            std::path::Path::new(&session.workspace),
            std::path::Path::new(common),
        )
        .ok()
    });
    // Writes by any program in the workspace, whatever the provider (AM4).
    let mut workspace_watch = spec["git_common_dir"].as_str().and_then(|common| {
        crate::workspace_watch::Watcher::new(
            std::path::Path::new(&session.workspace),
            std::path::Path::new(common),
        )
        .ok()
    });
    // OG3: what the agent's Git (traced) or Noon's writes there isn't its edit.
    if let (Some(observer), Some(watcher)) = (&git_observer, &workspace_watch) {
        watcher.follow_git(observer.writing());
    }
    // XP8: the task's copies of other projects: a watcher each, and the agent
    // given them as working folders.
    let all_copies: Vec<crate::place::CopySpec> =
        serde_json::from_value(spec["copies"].clone()).unwrap_or_default();
    let copies: Vec<&crate::place::CopySpec> = all_copies.iter().filter(|c| !c.removed).collect();
    let mut copy_watches: Vec<(String, crate::workspace_watch::Watcher)> = copies
        .iter()
        .filter_map(|copy| {
            crate::workspace_watch::Watcher::new(
                std::path::Path::new(&copy.workspace),
                std::path::Path::new(&copy.git_common_dir),
            )
            .ok()
            .map(|watcher| (copy.session_id.clone(), watcher))
        })
        .collect();
    let mut observer = if session.integration.as_deref() == Some("claude_hooks") {
        Some(Observer::Claude(crate::provider::ClaudeObserver::new(
            &session.id,
            std::path::Path::new(&session.workspace),
            spec["claude_batch"].as_bool().unwrap_or_else(|| {
                crate::tools::batch_supported(std::path::Path::new(&session.program))
            }),
        )?))
    } else if session.integration.as_deref() == Some("codex_hooks") {
        crate::codex::Observer::new(&session.id, std::path::Path::new(&session.workspace))
            .ok()
            .map(Observer::Codex)
    } else {
        None
    };
    let folders: Vec<std::path::PathBuf> =
        copies.iter().map(|c| c.workspace.clone().into()).collect();
    match &mut observer {
        Some(Observer::Claude(o)) => o.add_dirs(folders.clone()),
        Some(Observer::Codex(o)) => o.add_dirs(folders.clone()),
        None => {}
    }
    // AC4: Noon's read-only MCP server for the agent, its tools pre-approved,
    // unless the task was started with them off (never for a terminal task).
    let declared = match (
        spec["data_dir"].as_str(),
        session.agent_tools,
        &mut observer,
    ) {
        (Some(data), None | Some(true), Some(Observer::Claude(o))) => o
            .declare(std::path::Path::new(data), &session.project_id)
            .is_ok(),
        (Some(data), None | Some(true), Some(Observer::Codex(o))) => o
            .declare(std::path::Path::new(data), &session.project_id)
            .is_ok(),
        _ => false,
    };
    let pair = native_pty_system().openpty(PtySize {
        rows: 30,
        cols: 100,
        pixel_width: 0,
        pixel_height: 0,
    })?;
    // PL22: the agent starts through a shell that holds the task's marker as
    // descriptor 9 and then becomes the agent (the same process); what it starts
    // inherits the marker, so Stop finds a command that left the tree at once.
    let marker = spec["data_dir"]
        .as_str()
        .and_then(|data| crate::stop_tree::marker(std::path::Path::new(data), &session.id).ok());
    let mut command = match &marker {
        Some(path) => {
            let mut wrapped = CommandBuilder::new("/bin/sh");
            wrapped.arg("-c");
            wrapped.arg(crate::stop_tree::WRAPPER);
            wrapped.arg(path.as_os_str());
            wrapped.arg(&session.program);
            wrapped
        }
        None => CommandBuilder::new(&session.program),
    };
    command.args(&session.args);
    // RG1: the user's login shell environment, as the runtime read it; Atlas's
    // own variables below still win.
    for pair in spec["login_environment"].as_array().into_iter().flatten() {
        if let (Some(name), Some(value)) = (pair[0].as_str(), pair[1].as_str()) {
            command.env(name, value);
        }
    }
    let prompt = session
        .effective_prompt
        .as_deref()
        .unwrap_or(&session.title);
    let resume = spec["resume"].as_bool() == Some(true);
    let codex = matches!(
        session.integration.as_deref(),
        Some("codex_hooks" | "codex_terminal")
    );
    // N11: a Claude task that moved to another conversation (`/clear`,
    // `/resume`) resumes that one, its hooks following it from the start.
    if resume {
        if let (Some(Observer::Claude(o)), Some(data)) = (&mut observer, spec["data_dir"].as_str())
        {
            if let Some(id) =
                crate::conversation::saved_conversation(std::path::Path::new(data), &session.id)
            {
                let _ = o.continue_conversation(&id);
            }
        }
    }
    // PL5: the user's options for the agent (its model, its mode, others), before
    // Noon's own; a resumed Codex takes them after `resume --last`.
    if !(resume && codex) {
        command.args(&session.agent_options);
    }
    if resume {
        // The task's conversation continues without its prompt being sent again:
        // Claude Code by the session id Atlas gave it, Codex by its latest
        // session in this workspace (Codex filters `--last` by folder).
        match &observer {
            Some(Observer::Claude(observer)) => command.args(observer.resume_args()),
            Some(Observer::Codex(observer)) => {
                command.args(["resume", "--last"]);
                command.args(&session.agent_options);
                command.args(observer.hook_args()?);
            }
            None if codex => {
                command.args(["resume", "--last"]);
                command.args(&session.agent_options);
                command.args(["--no-daemon"]);
                command.args(crate::agent_title::codex_args());
            }
            None => anyhow::bail!("This task's agent can't be resumed"),
        }
    } else if let Some(observer) = &observer {
        match observer.args(prompt) {
            Ok(args) => command.args(args),
            Err(_) if session.integration.as_deref() == Some("codex_hooks") => {
                command.args(["--no-daemon"]);
                command.args(crate::agent_title::codex_args());
                command.args(["--", prompt])
            }
            Err(e) => return Err(e),
        }
    } else if codex {
        command.args(["--no-daemon"]);
        command.args(crate::agent_title::codex_args());
        command.args(["--", prompt]);
    }
    if let Some(Observer::Codex(observer)) = &observer {
        for (name, value) in observer.environment() {
            command.env(name, value);
        }
    }
    // AC2: what both agents' hook commands read to tell the agent about the
    // project's other tasks (environment never changes a hook's trust hash).
    if observer.is_some() {
        if let Some(data) = spec["data_dir"].as_str() {
            command.env(crate::agents::hooks::DATA_ENV, data);
        }
        command.env(crate::agents::hooks::PROJECT_ENV, &session.project_id);
        command.env(crate::agents::hooks::NOTES_ENV, "1");
        // Set either way, so a task started inside another never inherits it.
        command.env(
            crate::agents::hooks::TOOLS_ENV,
            if declared { "1" } else { "0" },
        );
    }
    // XP8: the copies, for every provider's hook commands (no database read).
    if !all_copies.is_empty() {
        command.env(
            crate::place::COPIES_ENV,
            serde_json::to_string(&all_copies)?,
        );
        if matches!(observer, Some(Observer::Claude(_))) {
            command.env("CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD", "1");
        }
    }
    command.cwd(&session.workspace);
    command.env("TERM", "xterm-256color");
    command.env("ATLAS_SESSION_ID", &session.id);
    if let Some((target, prefix)) = git_observer
        .as_ref()
        .and_then(|o| o.trace_environment.as_ref())
    {
        command.env("GIT_TRACE2_EVENT", target);
        command.env("GIT_TRACE2_PARENT_SID", prefix);
        command.env("GIT_TRACE2_ENV_VARS", crate::git_activity::TRACE_ENV_VARS);
    }
    for name in [
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_INDEX_FILE",
        "GIT_COMMON_DIR",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    ] {
        command.env_remove(name);
    }
    worktree.validate_locked(&identity)?;
    // Provider version/help probes may execute arbitrary installed code. Recheck
    // the original retained owner after those probes and before any PTY spawn.
    if iso_code::restricted::created_owner(&owner_record.intent)? != owner_record {
        anyhow::bail!("Noon ownership changed during provider probes; workspace retained");
    }
    let terminal_fd = pair.master.as_raw_fd().context("PTY has no descriptor")?;
    let terminal = Arc::new(duplicate_terminal(terminal_fd)?);
    // A Stop during the probes and setup since the lock: still no agent.
    if stop() {
        return before_launch();
    }
    let mut early = early.into_inner();
    let spawn_began = std::time::Instant::now();
    let child = pair.slave.spawn_command(command)?;
    drop(launch_lock);
    let pid = child.process_id().context("PTY child has no PID")? as i32;
    let state = Arc::new(Mutex::new(ChildState {
        child,
        exit_code: None,
    }));
    let watchdog_state = Arc::clone(&state);
    let mut owned = OwnedChild {
        state,
        pid,
        terminal: Arc::clone(&terminal),
    };
    // On Darwin, closing the final slave can discard unread terminal bytes.
    // Keep our slave alive through the bounded drain, including very short
    // children that finish before the output reader gets scheduled.
    let reader = pair.master.try_clone_reader()?;
    let readiness = duplicate_terminal(terminal_fd)?;
    let mut writer = pair.master.take_writer()?;
    // The agent runs: the watchdog takes it, or, if the parent went meanwhile,
    // it is ended now (the reader saw the end under the same lock).
    {
        let agent = Watched {
            pid,
            terminal: Arc::clone(&terminal),
            state: watchdog_state,
        };
        let mut slot = watched.lock().unwrap_or_else(|e| e.into_inner());
        if disconnected.load(Ordering::SeqCst) {
            drop(slot);
            std::thread::spawn(move || agent.parent_gone());
        } else {
            *slot = Some(agent);
        }
    }
    let (output_tx, output_rx) = mpsc::sync_channel(64);
    let child_done = Arc::new(AtomicBool::new(false));
    let reader_done = Arc::clone(&child_done);
    std::thread::spawn(move || {
        terminal_output(reader, readiness, reader_done, output_tx, wake);
    });
    let (write_tx, write_rx) = mpsc::sync_channel::<Vec<u8>>(16);
    std::thread::spawn(move || {
        while let Ok(bytes) = write_rx.recv() {
            if writer.write_all(&bytes).is_err() {
                break;
            }
        }
    });
    let milliseconds = |d: std::time::Duration| d.as_secs_f64() * 1000.0;
    emit(Event::Started {
        phases: Some(crate::server::start_timing::SupervisorPhases {
            setup_ms,
            launch_lock_ms: milliseconds(locked_at - lock_began),
            agent_setup_ms: milliseconds(spawn_began - locked_at),
            spawn_ms: milliseconds(spawn_began.elapsed()),
        }),
    })?;
    if workspace_watch.is_none() {
        emit(Event::Workspace {
            copy: None,
            observation: crate::git_activity::Metadata {
                source: crate::workspace_watch::SOURCE.into(),
                kind: "observer_state".into(),
                value: "unavailable".into(),
                file_id: None,
            },
        })?;
    }
    if git_observer.is_none() {
        emit(Event::Git {
            observation: crate::git_activity::Metadata {
                source: "git_status".into(),
                kind: "observer_state".into(),
                value: "unavailable".into(),
                file_id: None,
            },
        })?;
        emit(Event::Git {
            observation: crate::git_activity::Metadata {
                source: "git_trace2".into(),
                kind: "observer_state".into(),
                value: "unavailable".into(),
                file_id: None,
            },
        })?;
    }
    let mut stopping: Option<Instant> = None;
    let mut exit_code = None;
    // PL6: the title the agent sets on its terminal, sent at most every 2 s.
    let mut titles = crate::agent_title::Scanner::default();
    let titled = crate::agent_title::titled(session.integration.as_deref());
    let mut title_pending: Option<String> = None;
    let mut title_sent: Option<(String, Instant)> = None;
    let mut drain_deadline = None;
    // Codex's hooks don't list the commands a finished turn left running (Claude's
    // Stop does): its "review" waits for them, checked from the process tree. Ones
    // still running when the next turn starts (a dev server) settle: they hold no
    // later reply.
    let held_for_commands = matches!(observer, Some(Observer::Codex(_)));
    let mut held_review: Option<Instant> = None;
    let mut left_running = std::collections::BTreeSet::new();
    let mut settled_commands = std::collections::BTreeSet::new();
    // PL22: every process seen in the agent's tree, ended at Stop.
    let mut record = crate::stop_tree::Record::new(&session.id, marker.clone()).places(
        std::iter::once(std::path::PathBuf::from(&session.workspace)).chain(
            all_copies
                .iter()
                .map(|c| std::path::PathBuf::from(&c.workspace)),
        ),
    );
    record.watch_forks(pid);
    let mut commands_sent = 0;
    // `agent_choice`: a model or effort changed in the agent's own terminal.
    let mut choices = crate::agent_choice::Tracker::new(&session.agent_options, &session.provider);
    let mut typed = crate::agent_choice::Typing::default();
    // TP4: when output last left, so a redraw's reads soon after leave together.
    let mut output_sent: Option<Instant> = None;
    let mut pending = terminal::PendingInput::default();
    loop {
        if stopping.is_none() && exit_code.is_none() && record.look(pid, false) {
            let count = record.commands(pid);
            if count != commands_sent {
                commands_sent = count;
                emit(Event::Commands { count })?;
            }
        }
        if stopping.is_none() && exit_code.is_none() {
            if let Some(observer) = &mut git_observer {
                for observation in observer.poll() {
                    emit(Event::Git { observation })?;
                }
            }
            for (copy, watcher) in &mut copy_watches {
                for observation in watcher.poll() {
                    emit(Event::Workspace {
                        observation,
                        copy: Some(copy.clone()),
                    })?;
                }
            }
            if let Some(watcher) = &mut workspace_watch {
                for observation in watcher.poll() {
                    emit(Event::Workspace {
                        observation,
                        copy: None,
                    })?;
                }
            }
        }
        if let Some(observer) = &mut observer {
            for update in observer.poll() {
                match update {
                    crate::provider::Update::State(state) => {
                        held_review = None;
                        if held_for_commands && state == "review" {
                            left_running =
                                crate::background::commands(pid, crate::background::SETTLED);
                            settled_commands.retain(|c| left_running.contains(c));
                        }
                        if held_for_commands
                            && state == "review"
                            && !left_running.is_subset(&settled_commands)
                        {
                            held_review = Some(Instant::now() + crate::background::SAMPLE);
                            emit(Event::Agent {
                                state: "background".into(),
                            })?;
                        } else {
                            if state != "review" {
                                settled_commands.append(&mut left_running);
                            }
                            emit(Event::Agent { state })?;
                        }
                    }
                    crate::provider::Update::Activity(observation) => {
                        emit(Event::Activity { observation })?
                    }
                    crate::provider::Update::Choice { kind, value } => {
                        if let Some(change) = choices.seen(&kind, &value, typed.bursts()) {
                            emit(Event::Choice {
                                field: change.field.into(),
                                value: change.value,
                            })?;
                        }
                    }
                    // N11: Resume continues the conversation the task moved to.
                    crate::provider::Update::Conversation(id) => {
                        if let Some(data) = spec["data_dir"].as_str() {
                            let _ = crate::conversation::save_conversation(
                                std::path::Path::new(data),
                                &session.id,
                                &id,
                            );
                        }
                    }
                }
            }
        }
        if held_review.is_some_and(|at| Instant::now() >= at) {
            held_review = None;
            if stopping.is_none() && exit_code.is_none() {
                left_running = crate::background::commands(pid, crate::background::SETTLED);
                if left_running.is_subset(&settled_commands) {
                    emit(Event::Agent {
                        state: "review".into(),
                    })?;
                } else {
                    held_review = Some(Instant::now() + crate::background::SAMPLE);
                }
            }
        }
        if disconnected.load(Ordering::SeqCst) && stopping.is_none() {
            owned.signal(libc::SIGTERM);
            stopping = Some(Instant::now());
        }
        for _ in 0..16 {
            let Some(control) = early.pop_front().or_else(|| control_rx.try_recv().ok()) else {
                break;
            };
            match control {
                Control::Input { data } if stopping.is_none() => {
                    let bytes = base64::engine::general_purpose::STANDARD.decode(data)?;
                    typed.record(&bytes);
                    if bytes.len() > 4096 {
                        bail!("input exceeds 4096 bytes");
                    }
                    if !pending.push(bytes) {
                        emit(Event::Error {
                            message: "Terminal input queue is full; input was not delivered".into(),
                        })?;
                    }
                }
                Control::Resize { rows, cols } => pair.master.resize(PtySize {
                    rows: rows.clamp(1, 500),
                    cols: cols.clamp(1, 500),
                    pixel_width: 0,
                    pixel_height: 0,
                })?,
                Control::Interrupt if stopping.is_none() => {
                    // ETX targets the terminal's foreground job through the TTY driver.
                    if !pending.push(vec![3]) {
                        emit(Event::Error {
                            message: "Terminal input queue is full; interrupt was not delivered"
                                .into(),
                        })?;
                    }
                }
                Control::Stop if stopping.is_none() => {
                    pending.clear();
                    record.stopping(pid);
                    owned.signal(libc::SIGTERM);
                    stopping = Some(Instant::now());
                }
                Control::OwnWrite { path, until } => {
                    if let Some(watcher) = &mut workspace_watch {
                        let left = (until - crate::protocol::now()).clamp(0, 60_000);
                        watcher.expect_own_write(
                            path,
                            Instant::now() + Duration::from_millis(left as u64),
                        );
                    }
                }
                Control::GitWriting { until } => {
                    if let Some(observer) = &git_observer {
                        let left = (until - crate::protocol::now()).clamp(0, 330_000);
                        observer
                            .writing()
                            .hold_until(Instant::now() + Duration::from_millis(left as u64));
                    }
                }
                _ => {}
            }
        }
        pending.pump(&write_tx);
        if stopping.is_some_and(|at| at.elapsed() > Duration::from_millis(750)) {
            owned.signal(libc::SIGKILL);
        }
        if exit_code.is_none() && owned.exited()? {
            exit_code = Some(owned.reap()?);
            // PL22: after a Stop, what the agent started ends with it.
            if stopping.is_some() {
                let names = record.end(Duration::from_millis(750));
                if !names.is_empty() {
                    emit(Event::LeftAfterStop { names })?;
                }
            }
            child_done.store(true, Ordering::SeqCst);
            drain_deadline = Some(Instant::now() + Duration::from_millis(500));
        }
        // Fairness: noisy output cannot starve stop/resize/parent-death handling.
        // Reads drained together leave as one event, so a TUI's many small
        // redraws cost the runtime one message instead of one each.
        let mut merged = Vec::new();
        let flush = |merged: &mut Vec<u8>| -> Result<()> {
            if !merged.is_empty() {
                emit(Event::Output {
                    data: base64::engine::general_purpose::STANDARD.encode(&merged),
                })?;
                merged.clear();
            }
            Ok(())
        };
        for _ in 0..16 {
            match output_rx.try_recv() {
                Ok(bytes) => {
                    if let Some(title) = titled.then(|| titles.feed(&bytes)).flatten() {
                        title_pending = Some(title);
                    }
                    if merged.len() + bytes.len() > MERGED_OUTPUT {
                        flush(&mut merged)?;
                    }
                    merged.extend_from_slice(&bytes);
                }
                Err(mpsc::TryRecvError::Disconnected) if exit_code.is_some() => {
                    flush(&mut merged)?;
                    // PL6 review: the newest title, even within 2 s of the last.
                    let sent = title_sent.as_ref().map(|(t, _)| t.as_str());
                    if let Some(title) = crate::agent_title::last_unsent(&mut title_pending, sent) {
                        emit(Event::Title {
                            title,
                            source: "terminal".into(),
                        })?;
                    }
                    // PL22: the marker goes with the supervisor.
                    if let Some(marker) = &marker {
                        let _ = std::fs::remove_file(marker);
                    }
                    emit(Event::Exited {
                        code: exit_code.unwrap(),
                    })?;
                    return Ok(());
                }
                Err(_) => break,
            }
        }
        if !merged.is_empty() {
            output_sent = Some(Instant::now());
        }
        flush(&mut merged)?;
        if let Some(title) = title_pending.take() {
            match &title_sent {
                Some((sent, _)) if *sent == title => {}
                Some((_, at)) if at.elapsed() < Duration::from_secs(2) => {
                    title_pending = Some(title)
                }
                _ => {
                    emit(Event::Title {
                        title: title.clone(),
                        source: "terminal".into(),
                    })?;
                    title_sent = Some((title, Instant::now()));
                }
            }
        }
        if drain_deadline.is_some_and(|at| Instant::now() >= at) {
            let sent = title_sent.as_ref().map(|(t, _)| t.as_str());
            if let Some(title) = crate::agent_title::last_unsent(&mut title_pending, sent) {
                emit(Event::Title {
                    title,
                    source: "terminal".into(),
                })?;
            }
            emit(Event::Exited {
                code: exit_code.unwrap(),
            })?;
            return Ok(());
        }
        // TP4: wait for the next read or control, at most a pass (the observers
        // and timers keep their 10 ms). Output within 4 ms of the last batch
        // waits out the 4 ms so a redraw leaves as one event; a key never does.
        // Both wake senders gone (the control reader ended, the PTY reader
        // failed) while the agent runs: the wait returns at once, so sleep the
        // pass rather than spin until Stop.
        if let Err(mpsc::RecvTimeoutError::Disconnected) = woken.recv_timeout(PASS) {
            std::thread::sleep(PASS);
        }
        if let Some(quiet) = output_sent.map(|at| at.elapsed()).filter(|q| *q < MERGE) {
            match control_rx.try_recv() {
                Ok(control) => early.push_back(control),
                Err(_) => std::thread::sleep(MERGE - quiet),
            }
        }
    }
}
