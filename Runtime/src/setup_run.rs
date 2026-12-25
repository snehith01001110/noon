//! PL3: a new task's setup, run by its supervisor before the agent (and before
//! the launch lock, so a long install never holds the project's lock): for the
//! task's workspace, then each copy's, the files its project brings along
//! (`task_setup::bring`), then its project's command in a terminal of its own,
//! whose output is the task's first output. A command that fails or passes ten
//! minutes waits for Run Again, Start the Agent Anyway or Stop; Stop ends the
//! command's whole process group. Nothing here runs for a resumed task.
use crate::supervisor::Event;
use anyhow::Result;
use base64::Engine;
use portable_pty::{native_pty_system, CommandBuilder, PtySize};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::cell::Cell;
use std::path::Path;
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// One workspace's setup, as the runtime sends it in the specification.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Step {
    /// The task's id, or a copy's.
    pub session_id: String,
    /// The project's name, for the terminal's lines.
    pub name: String,
    /// The project's own folder (files are brought from here).
    pub root: String,
    pub workspace: String,
    #[serde(default)]
    pub bring: Vec<String>,
    #[serde(default)]
    pub command: Option<String>,
}

/// What the user chose after a failed setup.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Choice {
    RunAgain,
    StartAnyway,
}

pub enum Outcome {
    /// The agent starts next.
    Done,
    /// Stopped: no agent.
    Stopped,
}

fn say(text: &str, emit: &dyn Fn(Event) -> Result<()>) -> Result<()> {
    let data = base64::engine::general_purpose::STANDARD.encode(text.replace('\n', "\r\n"));
    emit(Event::Output { data })
}

fn size(bytes: u64) -> String {
    match bytes {
        b if b >= 1 << 30 => format!("{:.1} GB", b as f64 / (1u64 << 30) as f64),
        b if b >= 1 << 20 => format!("{:.1} MB", b as f64 / (1u64 << 20) as f64),
        b if b >= 1 << 10 => format!("{:.1} KB", b as f64 / 1024.0),
        b => format!("{b} bytes"),
    }
}

/// How long a command may run (ten minutes; a Debug build's tests can shorten it).
fn limit() -> Duration {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_TEST_SETUP_LIMIT_MS")
        .ok()
        .and_then(|v| v.parse().ok())
    {
        return Duration::from_millis(ms);
    }
    crate::task_setup::COMMAND_LIMIT
}

/// Runs every step; `stop` says a Stop arrived, `choice` holds the user's answer
/// after a failure (both read from the supervisor's control pipe).
pub fn run(
    steps: &[Step],
    temps: &crate::task_temp::Paths<'_>,
    login_environment: &Value,
    stop: &dyn Fn() -> bool,
    choice: &Cell<Option<Choice>>,
    emit: &dyn Fn(Event) -> Result<()>,
) -> Result<Outcome> {
    if steps.is_empty() {
        return Ok(Outcome::Done);
    }
    emit(Event::Setup {
        state: "running".into(),
        exit_code: None,
        timed_out: false,
    })?;
    for step in steps {
        if stop() {
            return Ok(Outcome::Stopped);
        }
        let workspace = Path::new(&step.workspace);
        // Files brought along; a failure waits for Run Again (copy again: what
        // is already there is kept) or Start the Agent Anyway (this step's
        // command is skipped too).
        let mut skip_command = false;
        while !step.bring.is_empty() {
            match crate::task_setup::bring(Path::new(&step.root), workspace, &step.bring, stop) {
                Ok(copied) => {
                    // What it got, file by file, kept in Noon's data for PL13.
                    if let Some(data) = temps.data {
                        if let Err(error) =
                            crate::task_setup::save_record(data, &step.session_id, &copied)
                        {
                            say(&format!("Noon: couldn't record what was brought along ({error:#}); Noon won't free this workspace by itself.\n"), emit)?;
                        }
                    }
                    let into = if steps.len() > 1 {
                        format!(" into your copy of {}", step.name)
                    } else {
                        String::new()
                    };
                    say(
                        &format!(
                            "Noon: brought along {} ({}){into}{}.\n",
                            crate::task_setup::plural(copied.files, "file"),
                            size(copied.bytes),
                            if copied.cloned { ", as clones" } else { "" }
                        ),
                        emit,
                    )?;
                    for kept in copied.kept.iter().take(10) {
                        say(&format!("Noon: kept the workspace's own {kept}.\n"), emit)?;
                    }
                    if !copied.unmatched.is_empty() {
                        say(
                            &format!("Noon: nothing matched {}.\n", copied.unmatched.join(", ")),
                            emit,
                        )?;
                    }
                    emit(Event::SetupCopied {
                        session: step.session_id.clone(),
                        files: copied.files,
                    })?;
                    break;
                }
                Err(error) if error.downcast_ref::<crate::task_setup::Stopped>().is_some() => {
                    return Ok(Outcome::Stopped)
                }
                Err(error) => {
                    say(
                        &format!("Noon: couldn't bring files along: {error:#}. Run it again, or start the agent anyway.\n"),
                        emit,
                    )?;
                    emit(Event::Setup {
                        state: "failed".into(),
                        exit_code: None,
                        timed_out: false,
                    })?;
                    match wait_for_choice(stop, choice) {
                        None => return Ok(Outcome::Stopped),
                        Some(Choice::RunAgain) => {
                            emit(Event::Setup {
                                state: "running".into(),
                                exit_code: None,
                                timed_out: false,
                            })?;
                        }
                        Some(Choice::StartAnyway) => {
                            skip_command = true;
                            break;
                        }
                    }
                }
            }
        }
        if !skip_command {
            if let Some(command) = step.command.as_deref().filter(|c| !c.trim().is_empty()) {
                loop {
                    match command_run(step, command, temps, login_environment, stop, emit)? {
                        CommandEnd::Stopped => return Ok(Outcome::Stopped),
                        CommandEnd::Exited(0) => break,
                        end => {
                            let (code, timed_out) = match end {
                                CommandEnd::Exited(code) => (Some(code), false),
                                _ => (None, true),
                            };
                            let why = if timed_out {
                                format!("took more than {} minutes", limit().as_secs() / 60)
                            } else {
                                format!("failed with exit status {}", code.unwrap_or(-1))
                            };
                            say(&format!("\nNoon: the setup command {why}. Run it again, or start the agent anyway.\n"), emit)?;
                            emit(Event::Setup {
                                state: "failed".into(),
                                exit_code: code,
                                timed_out,
                            })?;
                            match wait_for_choice(stop, choice) {
                                None => return Ok(Outcome::Stopped),
                                Some(Choice::RunAgain) => {
                                    emit(Event::Setup {
                                        state: "running".into(),
                                        exit_code: None,
                                        timed_out: false,
                                    })?;
                                    continue;
                                }
                                Some(Choice::StartAnyway) => break,
                            }
                        }
                    }
                }
            }
        }
    }
    emit(Event::Setup {
        state: "done".into(),
        exit_code: None,
        timed_out: false,
    })?;
    Ok(Outcome::Done)
}

fn wait_for_choice(stop: &dyn Fn() -> bool, choice: &Cell<Option<Choice>>) -> Option<Choice> {
    loop {
        if stop() {
            return None;
        }
        if let Some(chosen) = choice.take() {
            return Some(chosen);
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}

enum CommandEnd {
    Exited(i32),
    TimedOut,
    Stopped,
}

/// The command in a terminal of its own (its own session and process group), its
/// output sent as the task's; Stop and the time limit end its whole group.
fn command_run(
    step: &Step,
    command: &str,
    temps: &crate::task_temp::Paths<'_>,
    login_environment: &Value,
    stop: &dyn Fn() -> bool,
    emit: &dyn Fn(Event) -> Result<()>,
) -> Result<CommandEnd> {
    let pair = native_pty_system().openpty(PtySize {
        rows: 30,
        cols: 100,
        pixel_width: 0,
        pixel_height: 0,
    })?;
    // The user's login shell (as the runtime read its environment), else /bin/sh.
    let environment: Vec<(&str, &str)> = login_environment
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|pair| Some((pair[0].as_str()?, pair[1].as_str()?)))
        .collect();
    let shell = environment
        .iter()
        .find(|(name, value)| {
            *name == "SHELL" && value.starts_with('/') && Path::new(value).is_file()
        })
        .map_or("/bin/sh", |(_, value)| *value);
    let mut builder_shell = CommandBuilder::new(shell);
    for (name, value) in &environment {
        builder_shell.env(name, value);
    }
    builder_shell.args(["-c", command]);
    builder_shell.cwd(&step.workspace);
    builder_shell.env("TERM", "xterm-256color");
    builder_shell.env("NOON_PROJECT_ROOT", &step.root);
    builder_shell.env("NOON_WORKSPACE", &step.workspace);
    builder_shell.env("NOON_TASK_ID", &step.session_id);
    for name in [
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_INDEX_FILE",
        "GIT_COMMON_DIR",
    ] {
        builder_shell.env_remove(name);
    }
    // A Stop that came while files were copied: the command never starts.
    if stop() {
        return Ok(CommandEnd::Stopped);
    }
    let copy_temp = temps.for_copy(&step.session_id)?;
    if let Some(path) = copy_temp
        .as_ref()
        .map(crate::task_temp::Alias::path)
        .or_else(|| temps.primary())
    {
        builder_shell.env("TMPDIR", path);
    }
    say(&format!("Noon: running {command}\n"), emit)?;
    let mut child = pair.slave.spawn_command(builder_shell)?;
    drop(pair.slave);
    let pid = child.process_id().map(|p| p as i32);
    let mut reader = pair.master.try_clone_reader()?;
    let (tx, rx) = mpsc::sync_channel::<Vec<u8>>(64);
    std::thread::spawn(move || {
        let mut buffer = [0; 8192];
        while let Ok(n) = std::io::Read::read(&mut reader, &mut buffer) {
            if n == 0 || tx.send(buffer[..n].to_vec()).is_err() {
                break;
            }
        }
    });
    let deadline = Instant::now() + limit();
    let forward = |data: Vec<u8>| {
        emit(Event::Output {
            data: base64::engine::general_purpose::STANDARD.encode(data),
        })
    };
    let end = loop {
        while let Ok(data) = rx.try_recv() {
            forward(data)?;
        }
        if let Some(status) = child.try_wait()? {
            break CommandEnd::Exited(status.exit_code() as i32);
        }
        if stop() {
            end_group(pid, &mut child);
            break CommandEnd::Stopped;
        }
        if Instant::now() >= deadline {
            end_group(pid, &mut child);
            break CommandEnd::TimedOut;
        }
        if let Ok(data) = rx.recv_timeout(Duration::from_millis(50)) {
            forward(data)?;
        }
    };
    // What it printed last.
    let drained = Instant::now() + Duration::from_millis(300);
    while let Ok(data) = rx.recv_timeout(drained.saturating_duration_since(Instant::now())) {
        forward(data)?;
    }
    Ok(end)
}

/// SIGTERM to the command's process group, then SIGKILL after 750 ms; reaped.
fn end_group(pid: Option<i32>, child: &mut Box<dyn portable_pty::Child + Send + Sync>) {
    if let Some(pid) = pid.filter(|p| *p > 1) {
        unsafe { libc::kill(-pid, libc::SIGTERM) };
        let until = Instant::now() + Duration::from_millis(750);
        while Instant::now() < until {
            if child.try_wait().ok().flatten().is_some() {
                break;
            }
            std::thread::sleep(Duration::from_millis(25));
        }
        unsafe { libc::kill(-pid, libc::SIGKILL) };
    }
    let _ = child.kill();
    let _ = child.wait();
}
