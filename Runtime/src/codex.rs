//! Codex structured metadata through hooks, and the terminal launch contract,
//! for 0.160.0 and later. No transcript or patch inference; the files a finished
//! shell command plainly read come from its literal command (`shell_reads`).
use crate::provider::{safe_id, safe_tool, ClaudeActivity, Update};
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    io::Read,
    os::unix::{net::UnixDatagram, process::CommandExt},
    path::Path,
    process::{Command, Stdio},
    time::{Duration, Instant},
};

/// macOS refuses a local datagram over 2,048 bytes (`net.local.dgram.maxdgram`).
const PACKET_BYTES: usize = 2048;
/// A task's hook endpoint, owner and workspace reach the hook through these
/// variables, which Codex passes to hooks from its own process environment
/// (`--no-daemon` keeps the session in the process Atlas starts). Keeping them
/// out of the command keeps every task's hook definitions identical, so
/// Codex's trust in Atlas's hooks lasts beyond one task.
/// AG-R4a: the hook's program, the task's own runtime, is one of them too, so
/// the definitions are identical for every runtime build (Noon.app, a Play
/// build, a test's debug runtime) and Codex's trust in them is given once,
/// not replaced by each build in turn (Codex keeps one trust per hook slot).
const EVENTS_ENV: &str = "ATLAS_CODEX_EVENTS";
const OWNER_ENV: &str = "ATLAS_CODEX_OWNER";
const WORKSPACE_ENV: &str = "ATLAS_CODEX_WORKSPACE";
const PROGRAM_ENV: &str = "ATLAS_CODEX_HOOK";
/// The hook's command: Codex runs it with the user's shell (`-c`), which
/// expands the program from the task's environment (quoted: a path with
/// spaces stays one word). Without the variable it runs `true`, silently, as
/// the helper was without its variables.
const HOOK_COMMAND: &str = "\"${ATLAS_CODEX_HOOK:-/usr/bin/true}\" codex-event";
const TRACKING_LIMIT: usize = 256;
// Three separate Codex startups, including config/plugin discovery, must fit.
// A cold launch can exceed the former 450 ms total even though every
// probe succeeds; silently losing hooks then lasts for the app's cached choice.
const CAPABILITY_BUDGET: Duration = Duration::from_secs(2);
const EVENTS: [&str; 7] = [
    "SessionStart",
    "UserPromptSubmit",
    "PreToolUse",
    "PermissionRequest",
    "PostToolUse",
    "Stop",
    "Interrupt",
];
/// Packets the hook adds after a finished shell command, one per file it read or
/// searched. They are not Codex events: no hook is registered for them.
const SHELL_EVENTS: [&str; 2] = ["ShellRead", "ShellSearch"];

// The structured hook contract needs a Codex of 0.160.0 or later whose help
// still offers the options Atlas passes and whose hooks feature is stable, so
// a Codex update keeps it. Hook payloads were checked against 0.160.0 and
// 0.162.1's source (see `scripts/check_codex_hooks_upstream.py`); anything the
// helper can't read is dropped, never guessed. These probes never start an
// agent or change its configuration.
pub fn supported(program: &Path) -> bool {
    supported_checked(program, || true)
}
pub fn supported_checked(program: &Path, validate: impl Fn() -> bool) -> bool {
    let deadline = Instant::now() + CAPABILITY_BUDGET;
    supported_with_probes(program, validate, deadline, probe)
}
/// The oldest Codex whose launch Atlas has checked. Newer versions are
/// accepted while their help still offers the options Atlas passes, so a Codex
/// update keeps working; one that drops them falls back to a plain terminal.
const MINIMUM: (u64, u64, u64) = (0, 160, 0);

/// Why a Codex can't take a task through the terminal contract.
#[derive(Debug, PartialEq)]
pub enum TerminalRefusal {
    /// The version probe failed, timed out or printed something else.
    UnknownVersion,
    Older(String),
    MissingOptions(String),
    /// The repository changed while the probes ran.
    Changed,
}
impl TerminalRefusal {
    pub fn message(&self) -> String {
        match self {
            Self::UnknownVersion | Self::Changed => "Noon couldn’t read this Codex’s version. Click Rescan to try again; until then, save a draft to run it as a plain terminal.".into(),
            Self::Older(version) => format!("Codex {version} is older than Noon supports. Update Codex to 0.160.0 or later, then click Rescan."),
            Self::MissingOptions(version) => format!("Codex {version} doesn’t offer the options Noon starts it with (--no-daemon and a prompt). Noon needs an update for this Codex; until then, save a draft to run it as a plain terminal."),
        }
    }
}

/// `codex-cli X.Y.Z`, with an optional prerelease or build suffix, as numbers
/// and the printable version.
fn cli_version(output: &str) -> Option<((u64, u64, u64), String)> {
    let text = output.trim().strip_prefix("codex-cli ")?;
    let (core, suffix) = match text.find(['-', '+']) {
        Some(index) => text.split_at(index),
        None => (text, ""),
    };
    if text.len() > 64
        || !suffix
            .bytes()
            .skip(1)
            .all(|b| b.is_ascii_alphanumeric() || b == b'.')
        || suffix.len() == 1
    {
        return None;
    }
    let mut parts = core.split('.').map(|part| {
        (!part.is_empty() && part.len() <= 9 && part.bytes().all(|b| b.is_ascii_digit()))
            .then(|| part.parse::<u64>().ok())
            .flatten()
    });
    let version = (parts.next()??, parts.next()??, parts.next()??);
    parts.next().is_none().then(|| (version, text.to_owned()))
}

/// Prompt submission and foreground ownership do not require hook observation.
/// Versions without the checked options remain manual terminal launches.
pub fn terminal_supported_checked(program: &Path, validate: impl Fn() -> bool) -> bool {
    terminal_with_probes(
        program,
        validate,
        Instant::now() + Duration::from_millis(450),
        probe,
    )
    .is_ok()
}
/// The terminal contract for the providers list, with the reason it fails.
pub fn terminal_check(program: &Path) -> Result<(), TerminalRefusal> {
    terminal_with_probes(
        program,
        || true,
        Instant::now() + Duration::from_millis(450),
        probe,
    )
}
fn terminal_with_probes(
    program: &Path,
    validate: impl Fn() -> bool,
    deadline: Instant,
    mut run_probe: impl FnMut(&Path, &[&str], Instant) -> Option<String>,
) -> Result<(), TerminalRefusal> {
    if !validate() {
        return Err(TerminalRefusal::Changed);
    }
    let (version, text) = run_probe(program, &["--version"], deadline)
        .and_then(|output| cli_version(&output))
        .ok_or(TerminalRefusal::UnknownVersion)?;
    if version < MINIMUM {
        return Err(TerminalRefusal::Older(text));
    }
    if !validate() {
        return Err(TerminalRefusal::Changed);
    }
    if !run_probe(program, &["--help"], deadline)
        .is_some_and(|s| s.contains("--no-daemon") && s.contains("[PROMPT]"))
    {
        return Err(TerminalRefusal::MissingOptions(text));
    }
    if !validate() {
        return Err(TerminalRefusal::Changed);
    }
    Ok(())
}
// Keep coordination separate from process observation so the shared budget can
// be verified without assuming that the test thread is scheduled within it.
fn supported_with_probes(
    program: &Path,
    validate: impl Fn() -> bool,
    deadline: Instant,
    mut run_probe: impl FnMut(&Path, &[&str], Instant) -> Option<String>,
) -> bool {
    validate()
        && run_probe(program, &["--version"], deadline)
            .and_then(|output| cli_version(&output))
            .is_some_and(|(version, _)| version >= MINIMUM)
        && validate()
        && run_probe(program, &["--help"], deadline).is_some_and(|s| {
            s.contains("--no-daemon") && s.contains("--config") && s.contains("[PROMPT]")
        })
        && validate()
        && run_probe(program, &["features", "list"], deadline).is_some_and(|s| {
            s.lines().any(|line| {
                let fields: Vec<_> = line.split_whitespace().collect();
                fields == ["hooks", "stable", "true"]
            })
        })
}
pub(crate) fn probe(program: &Path, args: &[&str], deadline: Instant) -> Option<String> {
    use std::os::fd::AsRawFd;
    if Instant::now() >= deadline {
        return None;
    }
    let mut command = Command::new(program);
    // RG1: as the agent will run, for example finding `node` on the user's PATH.
    crate::login_env::apply(&mut command);
    let mut child = command
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn()
        .ok()?;
    let Some(mut stdout) = child.stdout.take() else {
        stop_probe(&mut child);
        return None;
    };
    let fd = stdout.as_raw_fd();
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
        stop_probe(&mut child);
        return None;
    }
    let mut bytes = Vec::new();
    loop {
        let mut buf = [0; 4096];
        match stdout.read(&mut buf) {
            Ok(n) => bytes.extend_from_slice(&buf[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {}
            Err(_) => {
                stop_probe(&mut child);
                return None;
            }
        }
        if bytes.len() > 16 * 1024 || Instant::now() >= deadline {
            // Still an owned, unreaped process: also clean up probe descendants.
            stop_probe(&mut child);
            return None;
        }
        // Observe exit without reaping: the leader PID/process-group ID must
        // remain ours until any inherited descendants have been terminated.
        let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
        let result = unsafe {
            libc::waitid(
                libc::P_PID,
                child.id(),
                &mut info,
                libc::WEXITED | libc::WNOHANG | libc::WNOWAIT,
            )
        };
        if result != 0 {
            stop_probe(&mut child);
            return None;
        }
        if unsafe { info.si_pid() } != 0 {
            unsafe {
                libc::kill(-(child.id() as i32), libc::SIGKILL);
            }
            let status = child.wait().ok()?;
            // Drain buffered output after exit without waiting on inherited pipes.
            loop {
                match stdout.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        bytes.extend_from_slice(&buf[..n]);
                        if bytes.len() > 16 * 1024 {
                            return None;
                        }
                    }
                }
            }
            return status
                .success()
                .then(|| String::from_utf8(bytes).ok())
                .flatten();
        }
        std::thread::sleep(Duration::from_millis(2));
    }
}

fn stop_probe(child: &mut std::process::Child) {
    // Only used while the child has not been reaped, so its process group is owned.
    unsafe {
        libc::kill(-(child.id() as i32), libc::SIGKILL);
    }
    let _ = child.wait();
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Packet {
    owner: String,
    thread: String,
    event: String,
    tool: String,
    actor: String,
    call: Option<String>,
    turn: Option<String>,
    root_start: bool,
    failed: bool,
    /// An event the hook received but couldn't read, perhaps a newer Codex's payload.
    /// Left out when false, so ordinary packets match earlier Atlas versions' format.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    unreadable: bool,
    /// The workspace file of a shell read or search. Left out otherwise, like `unreadable`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    file: Option<String>,
    /// AC2: on an `advice` packet only, what the agent was told.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    text: Option<String>,
}
impl Packet {
    /// Carries only the owner and, when readable, the thread.
    fn unreadable(owner: &str, thread: &str) -> Self {
        Packet {
            owner: owner.into(),
            thread: if safe_id(thread, 128) {
                thread.into()
            } else {
                String::new()
            },
            event: String::new(),
            tool: String::new(),
            actor: String::new(),
            call: None,
            turn: None,
            root_start: false,
            failed: false,
            unreadable: true,
            file: None,
            text: None,
        }
    }
    fn valid(&self) -> bool {
        if self.event == "asked" {
            // AC3: the agent asked one of Noon's tools (the MCP server's packet).
            return !self.unreadable
                && safe_id(&self.owner, 128)
                && (self.thread.is_empty() || safe_id(&self.thread, 128))
                && crate::agents::tools::is_tool(&self.tool)
                && (self.tool == "noon_file" || self.file.is_none())
                && self
                    .file
                    .as_ref()
                    .is_none_or(|f| crate::activity::safe_file_id(f))
                && self.text.is_none()
                && self.actor.is_empty()
                && self.call.is_none()
                && self.turn.is_none()
                && !self.root_start
                && !self.failed;
        }
        if self.event == "advice" {
            return !self.unreadable
                && safe_id(&self.owner, 128)
                && (self.thread.is_empty() || safe_id(&self.thread, 128))
                && matches!(self.tool.as_str(), "brief" | "delta" | "note")
                && self.text.as_ref().is_some_and(|t| {
                    !t.is_empty() && t.chars().count() <= crate::provider::ADVICE_CHARS
                })
                && (self.tool == "note")
                    == self
                        .file
                        .as_ref()
                        .is_some_and(|f| crate::activity::safe_file_id(f))
                && self.actor.is_empty()
                && self.call.is_none()
                && self.turn.is_none()
                && !self.root_start
                && !self.failed;
        }
        if self.text.is_some() {
            return false;
        }
        if self.unreadable {
            return safe_id(&self.owner, 128)
                && (self.thread.is_empty() || safe_id(&self.thread, 128))
                && self.event.is_empty()
                && self.tool.is_empty()
                && self.actor.is_empty()
                && self.call.is_none()
                && self.turn.is_none()
                && !self.root_start
                && !self.failed
                && self.file.is_none();
        }
        let shell = SHELL_EVENTS.contains(&self.event.as_str());
        if shell
            != self
                .file
                .as_ref()
                .is_some_and(|f| crate::activity::safe_file_id(f))
            || (shell && (self.call.is_none() || self.root_start || self.failed))
        {
            return false;
        }
        safe_id(&self.owner, 128)
            && safe_id(&self.thread, 128)
            && (shell || EVENTS.contains(&self.event.as_str()))
            && (self.actor.is_empty() || safe_id(&self.actor, 256))
            && self.call.as_ref().is_none_or(|s| safe_id(s, 512))
            && self.turn.as_ref().is_none_or(|s| safe_id(s, 128))
            && (if shell
                || matches!(
                    self.event.as_str(),
                    "PreToolUse" | "PermissionRequest" | "PostToolUse"
                ) {
                safe_tool(&self.tool)
            } else {
                self.tool.is_empty()
            })
            && (self.event == "SessionStart" || self.turn.is_some())
    }
}

#[derive(Default)]
struct PendingApproval {
    candidates: BTreeSet<String>,
    // An uncorrelated request cannot acquire proof from a later request.
    unresolved: bool,
}

pub struct Observer {
    directory: crate::private_tmp::Folder,
    socket: UnixDatagram,
    owner: String,
    workspace: std::path::PathBuf,
    thread: Option<String>,
    turn: Option<String>,
    seen_turns: VecDeque<String>,
    closed: bool,
    state: String,
    active: BTreeMap<(String, String), String>,
    uncorrelated: BTreeSet<(String, String)>,
    pending: BTreeMap<(String, String), PendingApproval>,
    recent: VecDeque<(String, String, String, String, String)>,
    gap: bool,
    gap_reason: &'static str,
    gap_reported: bool,
    /// AC4: Noon's MCP server, declared to Codex in `hook_args`.
    server: Option<toml::Value>,
}
impl Observer {
    pub fn new(owner: &str, workspace: &Path) -> Result<Self> {
        let directory = crate::private_tmp::Folder::create("atlas-codex-")?;
        let socket = UnixDatagram::bind(directory.path().join("events.sock"))?;
        socket.set_nonblocking(true)?;
        Ok(Self {
            directory,
            socket,
            owner: owner.into(),
            workspace: workspace.canonicalize()?,
            thread: None,
            turn: None,
            seen_turns: VecDeque::new(),
            closed: true,
            state: "connecting".into(),
            active: BTreeMap::new(),
            uncorrelated: BTreeSet::new(),
            pending: BTreeMap::new(),
            recent: VecDeque::new(),
            gap: false,
            gap_reason: "tracking_limit",
            gap_reported: false,
            server: None,
        })
    }
    pub fn args(&self, prompt: &str) -> Result<Vec<String>> {
        let mut args = self.hook_args()?;
        args.extend(["--".into(), prompt.into()]);
        Ok(args)
    }
    /// AC4: declares Noon's read-only MCP server for this task, its tools
    /// approved in its own options (`default_tools_approval_mode`).
    pub fn declare(&mut self, data: &Path, project: &str) -> Result<()> {
        let server = crate::agents::mcp::declaration(
            data,
            project,
            &self.owner,
            &self.directory.path().join("events.sock"),
            "codex",
        )?;
        self.server = Some(toml::Value::try_from(server)?);
        Ok(())
    }
    /// `--no-daemon` and the hook configuration, without a prompt (for `codex
    /// resume`, which takes the same options), and Noon's server once declared.
    pub fn hook_args(&self) -> Result<Vec<String>> {
        let command = toml::Value::String(HOOK_COMMAND.into()).to_string();
        let mut args = vec!["--no-daemon".into()];
        if let Some(server) = &self.server {
            // Each a `-c` of Codex's `mcp_servers.noon` (not hooks: no trust prompt).
            args.extend([
                "-c".into(),
                format!("mcp_servers.noon.command={}", server["command"]),
                "-c".into(),
                format!("mcp_servers.noon.args={}", server["args"]),
                "-c".into(),
                "mcp_servers.noon.startup_timeout_sec=5".into(),
                "-c".into(),
                "mcp_servers.noon.tool_timeout_sec=5".into(),
                "-c".into(),
                "mcp_servers.noon.default_tools_approval_mode=\"approve\"".into(),
            ]);
        }
        for event in EVENTS {
            // Codex gathers hook sources per config layer; this invocation layer
            // adds hooks alongside existing lower-layer hooks. Trust stays normal.
            args.extend(["-c".into(),format!("hooks.{event}=[{{matcher=\"\",hooks=[{{type=\"command\",command={command},timeout=2}}]}}]")]);
        }
        Ok(args)
    }
    /// The variables the hook reads; see `EVENTS_ENV`.
    pub fn environment(&self) -> [(&'static str, String); 4] {
        // Empty if unknown: the command then runs `true` (`:-`).
        let program = std::env::current_exe()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default();
        [
            (
                EVENTS_ENV,
                self.directory
                    .path()
                    .join("events.sock")
                    .to_string_lossy()
                    .into_owned(),
            ),
            (OWNER_ENV, self.owner.clone()),
            (WORKSPACE_ENV, self.workspace.to_string_lossy().into_owned()),
            (PROGRAM_ENV, program),
        ]
    }
    pub fn poll(&mut self) -> Vec<Update> {
        let mut result = Vec::new();
        let mut bytes = [0; PACKET_BYTES + 1];
        for _ in 0..16 {
            let n = match self.socket.recv(&mut bytes) {
                Ok(n) if n <= PACKET_BYTES => n,
                Ok(_) => continue,
                Err(_) => break,
            };
            let Ok(p) = serde_json::from_slice::<Packet>(&bytes[..n]) else {
                continue;
            };
            result.extend(self.accept(p));
        }
        result
    }
    /// Codex sent this task an event the hook couldn't read, so the task's state is no
    /// longer known: a lost Stop would otherwise leave "Working", a lost tool return
    /// "Needs approval", a lost prompt "Response finished". Atlas stops claiming any of
    /// them, waits for Codex's next prompt, and reports the gap once a turn.
    fn lost_event(&mut self, thread: &str) -> Vec<Update> {
        // Past the lifetime turn bound, observation has stopped for good.
        let retired = self.closed && self.seen_turns.len() == TRACKING_LIMIT;
        if retired || !(thread.is_empty() || self.thread.as_deref() == Some(thread)) {
            return vec![];
        }
        self.closed = true;
        self.active.clear();
        self.uncorrelated.clear();
        self.pending.clear();
        let mut out = Vec::new();
        if self.state != "connecting" {
            self.state = "connecting".into();
            out.push(Update::State(self.state.clone()));
        }
        if !self.gap_reported {
            self.gap_reported = true;
            out.push(Update::Activity(ClaudeActivity {
                kind: "observer_gap".into(),
                value: "unreadable_event".into(),
                file_id: None,
                actor_id: None,
                call_id: None,
                text: None,
            }));
        }
        out
    }
    fn accept(&mut self, p: Packet) -> Vec<Update> {
        if !p.valid() || p.owner != self.owner {
            return vec![];
        }
        // AC2: what the hook told the agent, AC3: what it asked Noon; neither
        // changes state.
        if p.event == "advice" || p.event == "asked" {
            if self
                .thread
                .as_ref()
                .is_some_and(|t| !p.thread.is_empty() && *t != p.thread)
            {
                return vec![];
            }
            return vec![Update::Activity(ClaudeActivity {
                kind: p.event,
                value: p.tool,
                file_id: p.file,
                actor_id: None,
                call_id: None,
                text: p.text,
            })];
        }
        if self.thread.is_none() && p.unreadable {
            return vec![];
        }
        if self.thread.is_none() {
            // UserPromptSubmit permits observation after the user trusts hooks
            // during an already-open CLI. Tools can never establish the owner.
            if !p.root_start
                || !p.actor.is_empty()
                || !matches!(p.event.as_str(), "SessionStart" | "UserPromptSubmit")
            {
                return vec![];
            }
            self.thread = Some(p.thread.clone());
        }
        if p.unreadable {
            return self.lost_event(&p.thread);
        }
        if self.thread.as_ref() != Some(&p.thread) {
            return vec![];
        }
        let previous = self.state.clone();
        if p.event == "SessionStart" {
            if self.state == "connecting" && p.root_start && p.actor.is_empty() {
                self.state = "ready".into();
            }
            return if previous != self.state {
                vec![Update::State(self.state.clone())]
            } else {
                vec![]
            };
        }
        let turn = p.turn.as_ref().unwrap();
        if p.event == "UserPromptSubmit" {
            if !p.root_start || !p.actor.is_empty() || self.seen_turns.contains(turn) {
                return vec![];
            }
            if self.seen_turns.len() == TRACKING_LIMIT {
                // Never forget an old root turn and later accept its replay.
                // Stop observing after the lifetime bound; the PTY is independent.
                self.closed = true;
                self.turn = None;
                self.active.clear();
                self.uncorrelated.clear();
                self.pending.clear();
                if !self.gap_reported {
                    self.gap_reported = true;
                    return vec![Update::Activity(ClaudeActivity {
                        kind: "observer_gap".into(),
                        value: "tracking_limit".into(),
                        file_id: None,
                        actor_id: None,
                        call_id: None,
                        text: None,
                    })];
                }
                return vec![];
            }
            self.seen_turns.push_back(turn.clone());
            self.turn = Some(turn.clone());
            self.closed = false;
            self.active.clear();
            self.uncorrelated.clear();
            self.pending.clear();
            self.recent.clear();
            self.gap = false;
            self.gap_reason = "tracking_limit";
            self.gap_reported = false;
            self.state = "working".into();
        } else if self.turn.as_ref() != Some(turn) || self.closed {
            return vec![];
        }
        if let Some(file) = p.file {
            // Attribution only: no tool tracking, duplicate key or state.
            return vec![Update::Activity(ClaudeActivity {
                kind: if p.event == "ShellRead" {
                    "read"
                } else {
                    "search"
                }
                .into(),
                value: p.tool,
                file_id: Some(file),
                actor_id: (!p.actor.is_empty()).then_some(p.actor),
                call_id: p.call,
                text: None,
            })];
        }
        let mut out = Vec::new();
        if let Some(call) = &p.call {
            let key = (
                turn.clone(),
                p.actor.clone(),
                call.clone(),
                p.event.clone(),
                p.tool.clone(),
            );
            if self.recent.contains(&key) {
                return vec![];
            }
            if self.recent.len() == TRACKING_LIMIT {
                self.recent.pop_front();
            }
            self.recent.push_back(key);
        }
        let mut kind = None;
        match p.event.as_str() {
            "PreToolUse" => {
                kind = Some("tool_started");
                if let Some(call) = &p.call {
                    let key = (p.actor.clone(), call.clone());
                    if let Some(tool) = self.active.get(&key) {
                        // Reusing an in-flight ID for a different tool must not
                        // abandon its pending candidates or grow stale sets.
                        if tool != &p.tool && !self.gap {
                            self.gap = true;
                            self.gap_reason = "correlation_conflict";
                        }
                    } else if self.active.len() < TRACKING_LIMIT {
                        self.active.insert(key, p.tool.clone());
                    } else {
                        self.gap = true;
                    }
                } else {
                    let key = (p.actor.clone(), p.tool.clone());
                    if self.uncorrelated.len() < TRACKING_LIMIT || self.uncorrelated.contains(&key)
                    {
                        self.uncorrelated.insert(key);
                    } else {
                        self.gap = true;
                    }
                }
            }
            "PermissionRequest" => {
                kind = Some("approval_requested");
                let key = (p.actor.clone(), p.tool.clone());
                if self.pending.len() < TRACKING_LIMIT || self.pending.contains_key(&key) {
                    let candidates: BTreeSet<_> = self
                        .active
                        .iter()
                        .filter_map(|((actor, call), tool)| {
                            (actor == &p.actor
                                && tool == &p.tool
                                && p.call.as_ref().is_none_or(|id| id == call))
                            .then_some(call.clone())
                        })
                        .collect();
                    let unresolved = candidates.is_empty()
                        || (p.call.is_none() && self.uncorrelated.contains(&key));
                    let candidate_count: usize =
                        self.pending.values().map(|p| p.candidates.len()).sum();
                    let pending = self.pending.entry(key).or_default();
                    pending.unresolved |= unresolved;
                    let additions = candidates.difference(&pending.candidates).count();
                    if candidate_count + additions <= TRACKING_LIMIT {
                        pending.candidates.extend(candidates);
                    } else {
                        pending.unresolved = true;
                        self.gap = true;
                    }
                } else {
                    self.gap = true;
                }
                self.state = "approval".into();
            }
            "PostToolUse" => {
                // A return is not a claim of success. No result text is inspected.
                kind = Some(if p.failed {
                    "tool_failed"
                } else {
                    "tool_finished"
                });
                if let Some(call) = &p.call {
                    let active_key = (p.actor.clone(), call.clone());
                    if self.active.get(&active_key) == Some(&p.tool) {
                        self.active.remove(&active_key);
                        let key = (p.actor.clone(), p.tool.clone());
                        if let Some(pending) = self.pending.get_mut(&key) {
                            let known = pending.candidates.remove(call);
                            if known
                                && pending.candidates.is_empty()
                                && !pending.unresolved
                                && !self.gap
                            {
                                self.pending.remove(&key);
                            }
                        }
                    }
                }
                if self.pending.is_empty() && !self.gap {
                    self.state = "working".into();
                }
            }
            "Stop" | "Interrupt" if p.actor.is_empty() => {
                self.closed = true;
                self.active.clear();
                self.uncorrelated.clear();
                self.pending.clear();
                self.gap = false;
                self.state = if p.event == "Stop" { "review" } else { "ready" }.into();
            }
            _ => {}
        }
        if let Some(kind) = kind {
            out.push(Update::Activity(ClaudeActivity {
                kind: kind.into(),
                value: p.tool,
                file_id: None,
                actor_id: (!p.actor.is_empty()).then_some(p.actor),
                call_id: p.call,
                text: None,
            }));
        }
        if self.gap && !self.gap_reported {
            self.gap_reported = true;
            out.push(Update::Activity(ClaudeActivity {
                kind: "observer_gap".into(),
                value: self.gap_reason.into(),
                file_id: None,
                actor_id: None,
                call_id: None,
                text: None,
            }));
        }
        if self.state != previous {
            out.push(Update::State(self.state.clone()));
        }
        out
    }
}

pub fn forward_hook() -> Result<()> {
    let args: Vec<_> = std::env::args().collect();
    if args.len() != 2 && args.len() != 5 {
        bail!("invalid hook arguments");
    }
    // Tasks started by an earlier Atlas pass the endpoint, owner and workspace
    // as arguments; current ones pass them in the environment.
    let task = if args.len() == 5 {
        Some((args[2].clone(), args[3].clone(), args[4].clone()))
    } else {
        let read = |name| std::env::var(name).ok().filter(|v: &String| !v.is_empty());
        read(EVENTS_ENV)
            .zip(read(OWNER_ENV))
            .zip(read(WORKSPACE_ENV))
            .map(|((events, owner), workspace)| (events, owner, workspace))
    };
    // Without them this isn't an Atlas task; there is nothing to report.
    let Some((endpoint, owner, workspace)) = task else {
        let _ = std::io::copy(&mut std::io::stdin().lock(), &mut std::io::sink());
        return Ok(());
    };
    // AC2: the raw payload is kept for what the agent is told (a patch's
    // paths are read before the command's 16 KiB rule).
    let mut raw = Vec::new();
    // A read that fails partway leaves what was read: an unreadable payload
    // is still reported as one (`read_hook`).
    let _ = std::io::stdin()
        .lock()
        .take(PAYLOAD_LIMIT + 1)
        .read_to_end(&mut raw);
    let Some(hook) = read_hook(&raw[..], PAYLOAD_LIMIT, &owner, &workspace) else {
        return Ok(());
    };
    let socket = UnixDatagram::unbound()?;
    // The event first, then its files, within one budget. The command is read only
    // after the event is sent, and a dropped file never affects the task's state.
    let deadline = Instant::now() + Duration::from_millis(100);
    let send = |packet: &Packet| -> Result<bool> {
        let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
            return Ok(false);
        };
        let bytes = serde_json::to_vec(packet)?;
        if bytes.len() > PACKET_BYTES {
            return Ok(true);
        }
        socket.set_write_timeout(Some(
            remaining.clamp(Duration::from_millis(1), Duration::from_millis(50)),
        ))?;
        Ok(matches!(
            crate::provider::send_by(deadline, || socket.send_to(&bytes, &endpoint)),
            Ok(true)
        ))
    };
    if !send(&hook.packet)? {
        return Ok(());
    }
    let reads = hook.reads(&workspace);
    for packet in &reads {
        if !send(packet)? {
            break;
        }
    }
    // AC2: the brief, delta or notes, after the hook's own packets.
    let p = &hook.packet;
    if p.unreadable || !p.actor.is_empty() {
        return Ok(());
    }
    let moment = if !reads.is_empty() {
        Some(crate::agents::hooks::Moment::Read(
            reads
                .iter()
                .filter_map(|r| crate::agents::facts::decode_path(r.file.as_deref()?))
                .collect(),
        ))
    } else if matches!(
        p.event.as_str(),
        "SessionStart" | "UserPromptSubmit" | "PreToolUse"
    ) {
        // Parsed again only for the events that may say something.
        serde_json::from_slice::<serde_json::Value>(&raw)
            .ok()
            .and_then(|value| crate::agents::hooks::codex_moment(&value, Path::new(&workspace)))
    } else {
        None
    };
    let (Some(moment), Some(folder)) = (moment, Path::new(&endpoint).parent()) else {
        return Ok(());
    };
    let Some(context) = crate::agents::hooks::Context::from_env(&owner, folder) else {
        return Ok(());
    };
    let Some(reply) = crate::agents::hooks::reply(&p.event, moment, &context) else {
        return Ok(());
    };
    use std::io::Write as _;
    let mut out = std::io::stdout().lock();
    if writeln!(out, "{}", reply.output)
        .and_then(|_| out.flush())
        .is_err()
    {
        return Ok(());
    }
    crate::agents::hooks::remember(&context, &reply);
    for advice in &reply.advice {
        let packet = Packet {
            owner: owner.clone(),
            thread: p.thread.clone(),
            event: "advice".into(),
            tool: advice.kind.into(),
            actor: String::new(),
            call: None,
            turn: None,
            root_start: false,
            failed: false,
            unreadable: false,
            file: advice
                .path
                .as_deref()
                .map(crate::agents::facts::encode_path),
            text: Some(crate::agents::hooks::packet_text(&advice.text)),
        };
        if !send(&packet)? {
            break;
        }
    }
    Ok(())
}

/// A readable hook payload: its packet and, for a finished shell command, the
/// command and the directory Codex reported.
struct Hook {
    packet: Packet,
    command: Option<String>,
    cwd: Option<String>,
}
impl Hook {
    /// One packet per workspace file the command read or searched. Codex reports the
    /// turn's directory, not a command's own `workdir`, so relative paths resolve
    /// against the turn's directory.
    fn reads(&self, workspace: &str) -> Vec<Packet> {
        let p = &self.packet;
        let Some(command) = self.command.as_deref() else {
            return Vec::new();
        };
        if p.unreadable
            || p.event != "PostToolUse"
            || p.tool != "Bash"
            || p.failed
            || p.call.is_none()
        {
            return Vec::new();
        }
        let cwd = self.cwd.as_deref().map(Path::new);
        crate::shell_reads::files(command, cwd, Path::new(workspace))
            .into_iter()
            .map(|(access, file)| Packet {
                owner: p.owner.clone(),
                thread: p.thread.clone(),
                event: match access {
                    crate::shell_reads::Access::Read => "ShellRead",
                    crate::shell_reads::Access::Search => "ShellSearch",
                }
                .into(),
                tool: p.tool.clone(),
                actor: p.actor.clone(),
                call: p.call.clone(),
                turn: p.turn.clone(),
                root_start: false,
                failed: false,
                unreadable: false,
                file: Some(file),
                text: None,
            })
            .filter(Packet::valid)
            .collect()
    }
}

/// A hook payload is read as a stream up to this size; larger ones are dropped.
const PAYLOAD_LIMIT: u64 = 64 * 1024 * 1024;

/// A field Atlas reads: absent or null, a string, or anything else. Anything else is
/// skipped without being kept, whatever its size.
#[derive(Default)]
enum Field {
    #[default]
    Missing,
    Text(String),
    Other,
}
impl<'de> Deserialize<'de> for Field {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct Visitor;
        impl<'de> serde::de::Visitor<'de> for Visitor {
            type Value = Field;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str("any JSON value")
            }
            fn visit_str<E>(self, v: &str) -> Result<Field, E> {
                Ok(Field::Text(v.to_owned()))
            }
            fn visit_string<E>(self, v: String) -> Result<Field, E> {
                Ok(Field::Text(v))
            }
            fn visit_unit<E>(self) -> Result<Field, E> {
                Ok(Field::Missing)
            }
            fn visit_none<E>(self) -> Result<Field, E> {
                Ok(Field::Missing)
            }
            fn visit_some<D: serde::Deserializer<'de>>(self, d: D) -> Result<Field, D::Error> {
                Field::deserialize(d)
            }
            fn visit_bool<E>(self, _: bool) -> Result<Field, E> {
                Ok(Field::Other)
            }
            fn visit_i64<E>(self, _: i64) -> Result<Field, E> {
                Ok(Field::Other)
            }
            fn visit_u64<E>(self, _: u64) -> Result<Field, E> {
                Ok(Field::Other)
            }
            fn visit_f64<E>(self, _: f64) -> Result<Field, E> {
                Ok(Field::Other)
            }
            fn visit_seq<A: serde::de::SeqAccess<'de>>(
                self,
                mut seq: A,
            ) -> Result<Field, A::Error> {
                while seq.next_element::<serde::de::IgnoredAny>()?.is_some() {}
                Ok(Field::Other)
            }
            fn visit_map<A: serde::de::MapAccess<'de>>(
                self,
                mut map: A,
            ) -> Result<Field, A::Error> {
                while map
                    .next_entry::<serde::de::IgnoredAny, serde::de::IgnoredAny>()?
                    .is_some()
                {}
                Ok(Field::Other)
            }
        }
        deserializer.deserialize_any(Visitor)
    }
}

/// `tool_response`: only an explicit boolean `isError`/`is_error` in an object is read;
/// the output itself, of any form or size, is skipped.
#[derive(Default)]
struct ResponseFlags {
    error: bool,
}
impl<'de> Deserialize<'de> for ResponseFlags {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct Visitor;
        impl<'de> serde::de::Visitor<'de> for Visitor {
            type Value = ResponseFlags;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str("any JSON value")
            }
            fn visit_map<A: serde::de::MapAccess<'de>>(
                self,
                mut map: A,
            ) -> Result<ResponseFlags, A::Error> {
                let mut error = false;
                while let Some(key) = map.next_key::<String>()? {
                    if key == "isError" || key == "is_error" {
                        error |= matches!(map.next_value::<Flag>()?, Flag(true));
                    } else {
                        map.next_value::<serde::de::IgnoredAny>()?;
                    }
                }
                Ok(ResponseFlags { error })
            }
            fn visit_seq<A: serde::de::SeqAccess<'de>>(
                self,
                mut seq: A,
            ) -> Result<ResponseFlags, A::Error> {
                while seq.next_element::<serde::de::IgnoredAny>()?.is_some() {}
                Ok(ResponseFlags::default())
            }
            fn visit_str<E>(self, _: &str) -> Result<ResponseFlags, E> {
                Ok(ResponseFlags::default())
            }
            fn visit_bool<E>(self, _: bool) -> Result<ResponseFlags, E> {
                Ok(ResponseFlags::default())
            }
            fn visit_i64<E>(self, _: i64) -> Result<ResponseFlags, E> {
                Ok(ResponseFlags::default())
            }
            fn visit_u64<E>(self, _: u64) -> Result<ResponseFlags, E> {
                Ok(ResponseFlags::default())
            }
            fn visit_f64<E>(self, _: f64) -> Result<ResponseFlags, E> {
                Ok(ResponseFlags::default())
            }
            fn visit_unit<E>(self) -> Result<ResponseFlags, E> {
                Ok(ResponseFlags::default())
            }
        }
        deserializer.deserialize_any(Visitor)
    }
}
/// True only for the JSON value `true`; anything else is skipped.
struct Flag(bool);
impl<'de> Deserialize<'de> for Flag {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct Visitor;
        impl<'de> serde::de::Visitor<'de> for Visitor {
            type Value = Flag;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str("any JSON value")
            }
            fn visit_bool<E>(self, v: bool) -> Result<Flag, E> {
                Ok(Flag(v))
            }
            fn visit_str<E>(self, _: &str) -> Result<Flag, E> {
                Ok(Flag(false))
            }
            fn visit_i64<E>(self, _: i64) -> Result<Flag, E> {
                Ok(Flag(false))
            }
            fn visit_u64<E>(self, _: u64) -> Result<Flag, E> {
                Ok(Flag(false))
            }
            fn visit_f64<E>(self, _: f64) -> Result<Flag, E> {
                Ok(Flag(false))
            }
            fn visit_unit<E>(self) -> Result<Flag, E> {
                Ok(Flag(false))
            }
            fn visit_seq<A: serde::de::SeqAccess<'de>>(self, mut seq: A) -> Result<Flag, A::Error> {
                while seq.next_element::<serde::de::IgnoredAny>()?.is_some() {}
                Ok(Flag(false))
            }
            fn visit_map<A: serde::de::MapAccess<'de>>(self, mut map: A) -> Result<Flag, A::Error> {
                while map
                    .next_entry::<serde::de::IgnoredAny, serde::de::IgnoredAny>()?
                    .is_some()
                {}
                Ok(Flag(false))
            }
        }
        deserializer.deserialize_any(Visitor)
    }
}

/// The fields of a hook payload Atlas reads; every other field is skipped unkept.
#[derive(Deserialize)]
struct Payload {
    #[serde(default)]
    hook_event_name: Field,
    #[serde(default)]
    session_id: Field,
    #[serde(default)]
    agent_id: Field,
    #[serde(default)]
    tool_use_id: Field,
    #[serde(default)]
    turn_id: Field,
    #[serde(default)]
    cwd: Field,
    #[serde(default)]
    source: Field,
    #[serde(default)]
    tool_name: Field,
    #[serde(default)]
    tool_response: ResponseFlags,
    #[serde(default)]
    tool_input: CommandInput,
}

/// `tool_input`: only a string `command` in an object is kept, and only up to the
/// length `shell_reads` reads; any other form or size is skipped, never unreadable.
#[derive(Default)]
struct CommandInput(Option<String>);
impl<'de> Deserialize<'de> for CommandInput {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct Visitor;
        impl<'de> serde::de::Visitor<'de> for Visitor {
            type Value = CommandInput;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str("any JSON value")
            }
            fn visit_map<A: serde::de::MapAccess<'de>>(
                self,
                mut map: A,
            ) -> Result<CommandInput, A::Error> {
                let mut command = None;
                while let Some(key) = map.next_key::<String>()? {
                    if key == "command" {
                        command = match map.next_value::<Field>()? {
                            Field::Text(text)
                                if text.len() <= crate::shell_reads::COMMAND_LIMIT =>
                            {
                                Some(text)
                            }
                            _ => None,
                        };
                    } else {
                        map.next_value::<serde::de::IgnoredAny>()?;
                    }
                }
                Ok(CommandInput(command))
            }
            fn visit_seq<A: serde::de::SeqAccess<'de>>(
                self,
                mut seq: A,
            ) -> Result<CommandInput, A::Error> {
                while seq.next_element::<serde::de::IgnoredAny>()?.is_some() {}
                Ok(CommandInput(None))
            }
            fn visit_str<E>(self, _: &str) -> Result<CommandInput, E> {
                Ok(CommandInput(None))
            }
            fn visit_bool<E>(self, _: bool) -> Result<CommandInput, E> {
                Ok(CommandInput(None))
            }
            fn visit_i64<E>(self, _: i64) -> Result<CommandInput, E> {
                Ok(CommandInput(None))
            }
            fn visit_u64<E>(self, _: u64) -> Result<CommandInput, E> {
                Ok(CommandInput(None))
            }
            fn visit_f64<E>(self, _: f64) -> Result<CommandInput, E> {
                Ok(CommandInput(None))
            }
            fn visit_unit<E>(self) -> Result<CommandInput, E> {
                Ok(CommandInput(None))
            }
        }
        deserializer.deserialize_any(Visitor)
    }
}

/// Counts what has been read, to tell a payload over the limit from a malformed one.
struct Counted<R> {
    inner: R,
    count: u64,
}
impl<R: Read> Read for Counted<R> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = self.inner.read(buf)?;
        self.count += n as u64;
        Ok(n)
    }
}

/// The packet for one hook payload. A payload whose form Atlas can't read (not JSON,
/// an unknown event, a field Atlas needs missing or of another type) becomes an
/// unreadable notice, so the observer never keeps a state it can no longer follow.
/// Size alone is never a change of form: large fields Atlas doesn't read are skipped,
/// and a payload over `limit` is dropped. Values outside Atlas's bounds (overlong or
/// unusual IDs and tool names) are dropped too, as they always were.
fn read_hook(input: impl Read, limit: u64, owner: &str, workspace: &str) -> Option<Hook> {
    let mut reader = Counted {
        inner: std::io::BufReader::with_capacity(64 * 1024, input.take(limit + 1)),
        count: 0,
    };
    let parsed = {
        let mut deserializer = serde_json::Deserializer::from_reader(&mut reader);
        Payload::deserialize(&mut deserializer)
            .and_then(|payload| deserializer.end().map(|_| payload))
    };
    if reader.count > limit {
        return None;
    }
    let unreadable = |thread: &str| {
        Some(Hook {
            packet: Packet::unreadable(owner, thread),
            command: None,
            cwd: None,
        })
    };
    let Ok(payload) = parsed else {
        return unreadable("");
    };
    let thread = match &payload.session_id {
        Field::Text(thread) => thread.as_str(),
        _ => return unreadable(""),
    };
    let lost = || unreadable(thread);
    let event = match &payload.hook_event_name {
        Field::Text(event) if EVENTS.contains(&event.as_str()) => event.as_str(),
        _ => return lost(),
    };
    let optional = |field: &Field| match field {
        Field::Missing => Some(None),
        Field::Text(text) => Some(Some(text.clone())),
        Field::Other => None,
    };
    let (Some(actor), Some(call), Some(turn)) = (
        optional(&payload.agent_id),
        optional(&payload.tool_use_id),
        optional(&payload.turn_id),
    ) else {
        return lost();
    };
    let tool_event = matches!(event, "PreToolUse" | "PermissionRequest" | "PostToolUse");
    let tool = match &payload.tool_name {
        Field::Text(tool) if tool_event => tool.clone(),
        _ if tool_event => return lost(),
        _ => String::new(),
    };
    if event != "SessionStart" && turn.is_none() {
        return lost();
    }
    let actor = actor.unwrap_or_default();
    let text = |field: &Field| match field {
        Field::Text(text) => Some(text.clone()),
        _ => None,
    };
    let root_start = actor.is_empty()
        && text(&payload.cwd)
            .and_then(|s| Path::new(&s).canonicalize().ok())
            .zip(Path::new(workspace).canonicalize().ok())
            .is_some_and(|(cwd, root)| cwd == root)
        && (event == "UserPromptSubmit"
            || event == "SessionStart"
                && matches!(text(&payload.source).as_deref(), Some("startup" | "resume")));
    let packet = Packet {
        owner: owner.into(),
        thread: thread.into(),
        event: event.into(),
        tool,
        actor,
        call,
        turn,
        root_start,
        failed: event == "PostToolUse" && payload.tool_response.error,
        unreadable: false,
        file: None,
        text: None,
    };
    packet.valid().then(|| Hook {
        packet,
        command: payload.tool_input.0,
        cwd: text(&payload.cwd),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;
    use std::os::unix::fs::PermissionsExt;

    fn packet(event: &str, actor: &str, call: Option<&str>) -> Packet {
        Packet {
            owner: "atlas-owner".into(),
            thread: "provider-thread".into(),
            event: event.into(),
            tool: if matches!(event, "PreToolUse" | "PostToolUse" | "PermissionRequest") {
                "Bash"
            } else {
                ""
            }
            .into(),
            actor: actor.into(),
            call: call.map(str::to_owned),
            turn: Some("turn-one".into()),
            root_start: actor.is_empty(),
            failed: false,
            unreadable: false,
            file: None,
            text: None,
        }
    }
    fn observer() -> (tempfile::TempDir, Observer) {
        let workspace = tempfile::tempdir().unwrap();
        let observer = Observer::new("atlas-owner", workspace.path()).unwrap();
        (workspace, observer)
    }
    fn working() -> (tempfile::TempDir, Observer) {
        let (workspace, mut o) = observer();
        o.accept(packet("UserPromptSubmit", "", None));
        (workspace, o)
    }
    fn activities(updates: &[Update]) -> Vec<&str> {
        updates
            .iter()
            .filter_map(|u| match u {
                Update::Activity(a) => Some(a.kind.as_str()),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn finished_shell_commands_report_the_workspace_files_they_read() {
        use base64::Engine;
        use serde_json::json;
        let workspace = tempfile::tempdir().unwrap();
        let root = workspace.path().canonicalize().unwrap();
        std::fs::create_dir(root.join("src")).unwrap();
        std::fs::write(root.join("src/a.rs"), "").unwrap();
        std::fs::write(root.join("b.md"), "").unwrap();
        let root_text = root.to_string_lossy().into_owned();
        let hook = |fields: Value| {
            let mut base = json!({"session_id":"provider-thread","turn_id":"turn-one","hook_event_name":"PostToolUse",
                                  "tool_name":"Bash","tool_use_id":"call","cwd":root_text,"tool_response":"output"});
            base.as_object_mut()
                .unwrap()
                .extend(fields.as_object().unwrap().clone());
            read_hook(
                base.to_string().as_bytes(),
                PAYLOAD_LIMIT,
                "atlas-owner",
                &root_text,
            )
            .unwrap()
        };
        let finished =
            hook(json!({"tool_input":{"command":"sed -n '1,20p' src/a.rs; rg -n x b.md missing"}}));
        let packets = finished.reads(&root_text);
        assert_eq!(
            packets.iter().map(|p| p.event.as_str()).collect::<Vec<_>>(),
            ["ShellRead", "ShellSearch"]
        );
        assert!(packets.iter().all(|p| p.valid()
            && p.call.as_deref() == Some("call")
            && p.turn.as_deref() == Some("turn-one")));
        // Other forms of the input are skipped, never unreadable; other tools and
        // events, and failed commands, read nothing.
        for input in [
            json!("cat b.md"),
            json!({"command": 3}),
            json!({"command": format!("cat b.md {}", "x".repeat(20_000))}),
        ] {
            let other = hook(json!({ "tool_input": input }));
            assert!(!other.packet.unreadable && other.reads(&root_text).is_empty());
        }
        for fields in [
            json!({"hook_event_name":"PreToolUse","tool_input":{"command":"cat b.md"}}),
            json!({"tool_name":"apply_patch","tool_input":{"command":"cat b.md"}}),
            json!({"tool_response":{"isError":true},"tool_input":{"command":"cat b.md"}}),
        ] {
            assert!(hook(fields).reads(&root_text).is_empty());
        }

        // The observer reports each file, without tracking or a change of state.
        let (_w, mut o) = working();
        let before = o.state.clone();
        let id = base64::engine::general_purpose::STANDARD.encode("src/a.rs");
        let shell = |event: &str, file: Option<&str>, call: Option<&str>| Packet {
            tool: "Bash".into(),
            file: file.map(str::to_owned),
            root_start: false,
            ..packet(event, "", call)
        };
        let updates = o.accept(shell("ShellRead", Some(&id), Some("call")));
        assert_eq!(activities(&updates), ["read"]);
        assert!(updates.iter().all(
            |u| matches!(u, Update::Activity(a) if a.file_id.as_deref() == Some(id.as_str()) && a.value == "Bash")
        ));
        assert_eq!(o.state, before);
        assert!(o.active.is_empty() && o.recent.is_empty());
        assert!(!shell("PostToolUse", Some(&id), Some("call")).valid());
        assert!(!shell("ShellRead", None, Some("call")).valid());
        assert!(!shell("ShellRead", Some(&id), None).valid());
        assert!(
            !shell("ShellRead", Some("Li4veA=="), Some("call")).valid(),
            "../x"
        );
        o.accept(packet("Stop", "", None));
        assert!(o
            .accept(shell("ShellSearch", Some(&id), Some("call")))
            .is_empty());
    }

    #[test]
    fn hook_payloads_are_read_as_a_stream_and_size_is_never_a_change_of_form() {
        let workspace = tempfile::tempdir().unwrap();
        let root = workspace.path().to_string_lossy().into_owned();
        let read = |payload: &str, limit: u64| {
            read_hook(payload.as_bytes(), limit, "atlas-owner", &root).map(|h| h.packet)
        };
        let event = |fields: serde_json::Value| {
            let mut base = serde_json::json!({"session_id":"thread","turn_id":"turn","hook_event_name":"PostToolUse",
                                              "tool_name":"mcp__browser__screenshot","tool_use_id":"call","cwd":root});
            base.as_object_mut()
                .unwrap()
                .extend(fields.as_object().unwrap().clone());
            base.to_string()
        };
        // A 2 MiB tool result, as an MCP screenshot gives, is an ordinary event.
        let image = "A".repeat(2 * 1024 * 1024);
        let big = event(
            serde_json::json!({"tool_response":{"content":[{"type":"image","data":image}],"isError":true},
                                           "tool_input":{"nested":[1,{"x":image.clone()}]}}),
        );
        let packet = read(&big, PAYLOAD_LIMIT).unwrap();
        assert!(!packet.unreadable && packet.failed && packet.tool == "mcp__browser__screenshot");
        // Only a boolean `true` marks a failure; any other response form is skipped.
        for response in [
            r#""isError: true""#,
            r#"{"isError":"true"}"#,
            "[true]",
            "null",
            "7",
        ] {
            let text = event(serde_json::json!({})).replacen(
                '{',
                &format!("{{\"tool_response\":{response},"),
                1,
            );
            let packet = read(&text, PAYLOAD_LIMIT).unwrap();
            assert!(!packet.unreadable && !packet.failed, "{response}");
        }
        // Over the limit: dropped, not a notice.
        assert!(read(&big, 1024 * 1024).is_none());
        // A change of form is a notice; the thread is kept when it is readable.
        for (payload, thread) in [
            ("{malformed".to_owned(), ""),
            (
                event(serde_json::json!({"hook_event_name":"Unknown"})),
                "thread",
            ),
            (event(serde_json::json!({"turn_id":123})), "thread"),
            (event(serde_json::json!({"agent_id":{"id":"x"}})), "thread"),
            (event(serde_json::json!({"tool_name":null})), "thread"),
            (event(serde_json::json!({"session_id":7})), ""),
            (
                r#"{"hook_event_name":"Stop","session_id":"thread"}"#.to_owned(),
                "thread",
            ),
        ] {
            let notice = read(&payload, PAYLOAD_LIMIT).unwrap();
            assert!(
                notice.unreadable && notice.valid() && notice.thread == thread,
                "{payload}"
            );
        }
        // Values outside Atlas's bounds are dropped, as before.
        for fields in [
            serde_json::json!({"session_id":"x".repeat(129)}),
            serde_json::json!({"tool_name":"has space"}),
        ] {
            assert!(read(&event(fields), PAYLOAD_LIMIT).is_none());
        }
        // SessionStart needs no turn, and the root start is recognised.
        let start = format!(
            r#"{{"hook_event_name":"SessionStart","session_id":"thread","source":"startup","cwd":{}}}"#,
            serde_json::Value::String(root.clone())
        );
        let packet = read(&start, PAYLOAD_LIMIT).unwrap();
        assert!(!packet.unreadable && packet.root_start && packet.turn.is_none());
    }

    #[test]
    fn unreadable_events_stop_claiming_a_state_until_the_next_prompt() {
        let lost = |thread: &str| Packet::unreadable("atlas-owner", thread);
        // Before a thread is bound, and from another owner or thread, nothing changes.
        let (_workspace, mut o) = observer();
        assert!(o.accept(lost("provider-thread")).is_empty());
        let (_workspace, mut o) = working();
        let mut foreign = lost("provider-thread");
        foreign.owner = "other-owner".into();
        assert!(o.accept(foreign).is_empty());
        assert!(o.accept(lost("other-thread")).is_empty());
        assert!(!o
            .accept(packet("PermissionRequest", "", Some("call")))
            .is_empty());
        assert_eq!(o.state, "approval");
        // A lost tool return no longer leaves "Needs approval" standing.
        let updates = o.accept(lost(""));
        assert!(matches!(&updates[0], Update::State(state) if state == "connecting"));
        assert_eq!(activities(&updates), ["observer_gap"]);
        assert!(o.accept(lost("provider-thread")).is_empty());
        // The rest of that turn is not followed; the next prompt resumes.
        assert!(o.accept(packet("PostToolUse", "", Some("call"))).is_empty());
        assert!(o.accept(packet("Stop", "", None)).is_empty());
        let mut next = packet("UserPromptSubmit", "", None);
        next.turn = Some("turn-two".into());
        assert!(matches!(&o.accept(next)[..], [Update::State(state)] if state == "working"));
        // A lost prompt after a finished turn no longer leaves "Response finished".
        let mut stop = packet("Stop", "", None);
        stop.turn = Some("turn-two".into());
        o.accept(stop);
        assert_eq!(o.state, "review");
        let updates = o.accept(lost("provider-thread"));
        assert!(matches!(&updates[0], Update::State(state) if state == "connecting"));
        // The notice is valid only in its minimal form.
        let mut forged = lost("provider-thread");
        forged.event = "Stop".into();
        assert!(!forged.valid());
        let ordinary = serde_json::to_string(&packet("Stop", "", None)).unwrap();
        assert!(!ordinary.contains("unreadable"));
    }

    #[test]
    fn only_root_start_binds_and_foreign_threads_cannot_change_attention() {
        let (_workspace, mut o) = observer();
        for p in [
            packet("PreToolUse", "", Some("a")),
            packet("SessionStart", "child", None),
        ] {
            assert!(o.accept(p).is_empty());
            assert!(o.thread.is_none());
        }
        let mut wrong_cwd = packet("SessionStart", "", None);
        wrong_cwd.root_start = false;
        assert!(o.accept(wrong_cwd).is_empty());
        o.accept(packet("SessionStart", "", None));
        assert_eq!(o.state, "ready");
        o.accept(packet("UserPromptSubmit", "", None));
        let mut foreign = packet("PermissionRequest", "", None);
        foreign.thread = "other-thread".into();
        assert!(o.accept(foreign).is_empty());
        let mut foreign = packet("Stop", "", None);
        foreign.owner = "other-owner".into();
        assert!(o.accept(foreign).is_empty());
        assert_eq!(o.state, "working");
    }

    #[test]
    fn concurrent_actor_calls_and_wrong_tool_returns_preserve_approval() {
        let (_workspace, mut o) = working();
        for (actor, call) in [("", "a"), ("", "b"), ("child", "a")] {
            o.accept(packet("PreToolUse", actor, Some(call)));
            o.accept(packet("PermissionRequest", actor, None));
        }
        let mut wrong = packet("PostToolUse", "", Some("a"));
        wrong.tool = "apply_patch".into();
        o.accept(wrong);
        assert_eq!(o.active.len(), 3);
        o.accept(packet("PostToolUse", "", Some("a")));
        o.accept(packet("PostToolUse", "child", Some("a")));
        assert_eq!(o.state, "approval");
        o.accept(packet("PostToolUse", "", Some("b")));
        assert_eq!(o.state, "working");
        assert!(o.pending.is_empty());
    }

    #[test]
    fn uncorrelated_approval_waits_for_root_turn_boundary() {
        let (_workspace, mut o) = working();
        o.accept(packet("PermissionRequest", "", None));
        o.accept(packet("PostToolUse", "", Some("unseen")));
        o.accept(packet("PostToolUse", "", None));
        o.accept(packet("Stop", "child", None));
        assert_eq!(o.state, "approval");
        o.accept(packet("Stop", "", None));
        assert_eq!(o.state, "review");
    }

    #[test]
    fn duplicate_late_compaction_and_old_turn_events_do_not_reopen_turns() {
        let (_workspace, mut o) = working();
        assert_eq!(
            activities(&o.accept(packet("PreToolUse", "", Some("a")))),
            ["tool_started"]
        );
        assert!(o.accept(packet("PreToolUse", "", Some("a"))).is_empty());
        let mut compact = packet("SessionStart", "", None);
        compact.root_start = false;
        assert!(o.accept(compact).is_empty());
        o.accept(packet("Interrupt", "", None));
        assert_eq!(o.state, "ready");
        assert!(o.accept(packet("PostToolUse", "", Some("a"))).is_empty());
        assert!(o.accept(packet("UserPromptSubmit", "", None)).is_empty());
        let mut next = packet("UserPromptSubmit", "", None);
        next.turn = Some("turn-two".into());
        o.accept(next);
        assert!(o.accept(packet("Stop", "", None)).is_empty());
        assert_eq!(o.state, "working");
        let mut outside = packet("UserPromptSubmit", "", None);
        outside.turn = Some("outside-turn".into());
        outside.root_start = false;
        assert!(o.accept(outside).is_empty());
    }

    #[test]
    fn tracking_pressure_reports_once_and_cannot_clear_untracked_approvals() {
        let (_workspace, mut o) = working();
        let mut gaps = 0;
        for n in 0..TRACKING_LIMIT + 20 {
            let updates = o.accept(packet("PreToolUse", "", Some(&format!("call-{n}"))));
            gaps += activities(&updates)
                .iter()
                .filter(|s| **s == "observer_gap")
                .count();
        }
        assert_eq!(gaps, 1);
        assert_eq!(o.active.len(), TRACKING_LIMIT);
        assert_eq!(o.recent.len(), TRACKING_LIMIT);
        o.accept(packet("PermissionRequest", "", None));
        for n in 0..TRACKING_LIMIT {
            o.accept(packet("PostToolUse", "", Some(&format!("call-{n}"))));
        }
        assert_eq!(o.state, "approval");
        o.accept(packet("Stop", "", None));
        assert_eq!(o.state, "review");
    }

    #[test]
    fn helper_arguments_are_literal_additive_configs_without_permission_overrides() {
        let (_workspace, o) = observer();
        let prompt = "-literal $(touch injected)\nsecond line";
        let args = o.args(prompt).unwrap();
        assert_eq!(args.first().unwrap(), "--no-daemon");
        assert_eq!(&args[args.len() - 2..], ["--", prompt]);
        assert_eq!(args.len(), 17);
        for pair in args[1..15].chunks(2) {
            assert_eq!(pair[0], "-c");
            let config: toml::Value = pair[1].parse().unwrap();
            let root = config.as_table().unwrap();
            assert_eq!(root.len(), 1);
            let hooks = root["hooks"].as_table().unwrap();
            assert_eq!(hooks.len(), 1);
            let entry = hooks.values().next().unwrap()[0]["hooks"][0]
                .as_table()
                .unwrap();
            assert_eq!(entry["type"].as_str(), Some("command"));
            assert_eq!(entry["timeout"].as_integer(), Some(2));
            // AG-R4a: no path of this runtime's in it.
            assert_eq!(entry["command"].as_str(), Some(HOOK_COMMAND));
        }
        // Every task's hooks are identical, so Codex's trust in them persists;
        // the task's details are in the environment.
        let (_other_workspace, other) = observer();
        assert_eq!(other.args(prompt).unwrap(), args);
        let environment = o.environment();
        assert_eq!(
            environment.clone().map(|(name, _)| name),
            [EVENTS_ENV, OWNER_ENV, WORKSPACE_ENV, PROGRAM_ENV]
        );
        assert_ne!(environment, other.environment());
        assert!(environment[0].1.ends_with("/events.sock"));
        assert_eq!(
            std::path::Path::new(&environment[3].1),
            std::env::current_exe().unwrap()
        );
        assert!(!args.iter().any(|s| s.contains(&environment[3].1)));
        assert!(!args.iter().any(|s| s.contains("bypass")
            || s.contains("approval_policy")
            || s.contains("sandbox_mode")));
    }

    #[test]
    fn capability_probes_fail_closed_and_bound_time_and_output() {
        let dir = tempfile::tempdir().unwrap();
        let fake = dir.path().join("codex");
        let write = |body: &str| {
            std::fs::write(&fake, format!("#!/bin/sh\n{body}\n")).unwrap();
            std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o700)).unwrap();
        };
        let known = "case \"$1\" in --version) echo 'codex-cli 0.160.0';; --help) echo '--no-daemon --config [PROMPT]';; features) echo 'hooks stable true';; esac";
        write(known);
        assert!(supported(&fake));
        write(&known.replace("0.160.0", "0.162.1"));
        assert!(supported(&fake));
        write(&known.replace("0.160.0", "0.159.0"));
        assert!(!supported(&fake));
        write(&known.replace("--config ", ""));
        assert!(!supported(&fake));
        write(&known.replace("stable true", "stable false"));
        assert!(!supported(&fake));
        write("exec /bin/sleep 90");
        let start = Instant::now();
        assert!(!supported(&fake));
        assert!(start.elapsed() < CAPABILITY_BUDGET + Duration::from_secs(1));
        write("exec /usr/bin/yes x");
        assert!(!supported(&fake));
    }

    #[test]
    fn packet_schema_rejects_malformed_correlations_and_missing_turns() {
        let mut p = packet("PostToolUse", "", Some("a"));
        p.call = Some("SECRET with spaces".into());
        assert!(!p.valid());
        p.call = None;
        p.turn = None;
        assert!(!p.valid());
        p.event = "StopFailure".into();
        assert!(!p.valid());
        let mut value = serde_json::to_value(packet("Stop", "", None)).unwrap();
        value["private_output"] = Value::String("secret".into());
        assert!(serde_json::from_value::<Packet>(value).is_err());
    }

    #[test]
    fn lifetime_turn_bound_never_forgets_a_replayed_root() {
        let (_workspace, mut o) = observer();
        for n in 0..TRACKING_LIMIT {
            let mut p = packet("UserPromptSubmit", "", None);
            p.turn = Some(format!("turn-{n}"));
            o.accept(p);
        }
        let mut overflow = packet("UserPromptSubmit", "", None);
        overflow.turn = Some("overflow".into());
        assert_eq!(activities(&o.accept(overflow)), ["observer_gap"]);
        assert!(o.closed && o.turn.is_none());
        let mut replay = packet("UserPromptSubmit", "", None);
        replay.turn = Some("turn-0".into());
        assert!(o.accept(replay).is_empty());
        assert!(o.closed && o.turn.is_none());
        assert_eq!(o.seen_turns.len(), TRACKING_LIMIT);
    }

    #[test]
    fn review_unknown_approval_survives_later_correlated_same_tool_request() {
        let (_workspace, mut o) = working();
        o.accept(packet("PermissionRequest", "", None));
        o.accept(packet("PreToolUse", "", Some("later")));
        o.accept(packet("PermissionRequest", "", None));
        o.accept(packet("PostToolUse", "", Some("later")));
        assert_eq!(o.state, "approval");
    }

    #[test]
    fn review_supplied_permission_call_cannot_borrow_another_active_call() {
        let (_workspace, mut o) = working();
        o.accept(packet("PreToolUse", "", Some("known")));
        o.accept(packet("PermissionRequest", "", Some("unknown")));
        o.accept(packet("PostToolUse", "", Some("known")));
        assert_eq!(o.state, "approval");
    }

    #[test]
    fn review_uncorrelated_tool_start_prevents_false_approval_clearance() {
        let (_workspace, mut o) = working();
        o.accept(packet("PreToolUse", "", Some("known")));
        o.accept(packet("PreToolUse", "", None));
        o.accept(packet("PermissionRequest", "", None));
        o.accept(packet("PostToolUse", "", Some("known")));
        assert_eq!(o.state, "approval");
    }

    #[test]
    fn review_reused_call_ids_cannot_accumulate_unbounded_pending_candidates() {
        let (_workspace, mut o) = working();
        for n in 0..TRACKING_LIMIT + 20 {
            let call = format!("call-{n}");
            o.accept(packet("PreToolUse", "", Some(&call)));
            o.accept(packet("PermissionRequest", "", None));
            let mut conflicting = packet("PreToolUse", "", Some(&call));
            conflicting.tool = "apply_patch".into();
            o.accept(conflicting);
            let mut returned = packet("PostToolUse", "", Some(&call));
            returned.tool = "apply_patch".into();
            o.accept(returned);
        }
        assert!(
            o.pending
                .values()
                .map(|p| p.candidates.len())
                .sum::<usize>()
                <= TRACKING_LIMIT
        );
    }

    #[test]
    fn review_successful_probe_cleans_up_inherited_process_group() {
        let dir = tempfile::tempdir().unwrap();
        let fake = dir.path().join("codex");
        let marker = dir.path().join("leaked");
        std::fs::write(&fake, format!("#!/bin/sh\n(/bin/sleep 0.1; echo leaked > '{}') >/dev/null 2>&1 &\necho codex-cli\n", marker.display())).unwrap();
        std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o700)).unwrap();
        assert_eq!(
            probe(
                &fake,
                &["--version"],
                Instant::now() + Duration::from_millis(450)
            )
            .as_deref(),
            Some("codex-cli\n")
        );
        std::thread::sleep(Duration::from_millis(300));
        assert!(
            !marker.exists(),
            "probe returned while its descendant kept executing"
        );
    }

    #[test]
    fn review_capability_budget_is_shared_independent_of_test_scheduling() {
        for (durations, expected, expected_calls) in [
            ([200, 0, 0], true, 3),
            ([600, 600, 600], true, 3),
            ([1000, 1000, 0], false, 2),
            ([800, 800, 800], false, 3),
            ([2000, 0, 0], false, 1),
        ] {
            let start = Instant::now();
            let deadline = start + CAPABILITY_BUDGET;
            let program = Path::new("/private/capability-budget-fixture");
            let mut calls = 0;
            let mut elapsed = Duration::ZERO;
            let supported = supported_with_probes(
                program,
                || true,
                deadline,
                |received_program, args, received_deadline| {
                    assert_eq!(received_program, program);
                    assert_eq!(
                        received_deadline, deadline,
                        "a later stage reset the budget"
                    );
                    let expected_args: &[&str] = [
                        &["--version"][..],
                        &["--help"][..],
                        &["features", "list"][..],
                    ][calls];
                    assert_eq!(args, expected_args);
                    elapsed += Duration::from_millis(durations[calls]);
                    calls += 1;
                    if start + elapsed >= received_deadline {
                        return None;
                    }
                    Some(
                        match args {
                            ["--version"] => "codex-cli 0.160.0",
                            ["--help"] => "--no-daemon --config [PROMPT]",
                            ["features", "list"] => "hooks stable true",
                            _ => unreachable!(),
                        }
                        .into(),
                    )
                },
            );
            assert_eq!(supported, expected, "stage durations {durations:?}");
            assert_eq!(calls, expected_calls, "probing must stop at the deadline");
        }
    }

    #[test]
    fn terminal_contract_revalidates_identity_between_probes_and_before_admission() {
        use std::cell::Cell;
        for valid_checks in 0..=3 {
            let validations = Cell::new(0);
            let mut probes = 0;
            let deadline = Instant::now() + Duration::from_millis(450);
            let supported = terminal_with_probes(
                Path::new("/private/terminal-contract-fixture"),
                || {
                    let count = validations.get();
                    validations.set(count + 1);
                    count < valid_checks
                },
                deadline,
                |_, args, received_deadline| {
                    assert_eq!(received_deadline, deadline);
                    probes += 1;
                    Some(
                        match args {
                            ["--version"] => "codex-cli 0.162.0",
                            ["--help"] => "--no-daemon [PROMPT]",
                            _ => panic!("terminal support must not probe hooks"),
                        }
                        .into(),
                    )
                },
            );
            assert_eq!(supported.is_ok(), valid_checks == 3);
            assert_eq!(probes, valid_checks.min(2));
        }
    }

    #[test]
    fn terminal_contract_accepts_newer_versions_that_keep_the_options() {
        let check = |version: &str, help: &str| {
            terminal_with_probes(
                Path::new("/private/terminal-contract-fixture"),
                || true,
                Instant::now() + Duration::from_millis(450),
                |_, args, _| {
                    Some(
                        match args {
                            ["--version"] => version,
                            ["--help"] => help,
                            _ => panic!("terminal support must not probe hooks"),
                        }
                        .into(),
                    )
                },
            )
        };
        let help = "Usage: codex [OPTIONS] [PROMPT]\n      --no-daemon";
        for version in [
            "codex-cli 0.160.0",
            "codex-cli 0.161.0",
            "codex-cli 0.162.1\n",
            "codex-cli 0.170.12",
            "codex-cli 1.0.0",
            "codex-cli 0.163.0-alpha.2",
        ] {
            assert_eq!(check(version, help), Ok(()), "{version}");
        }
        assert_eq!(
            check("codex-cli 0.159.9", help),
            Err(TerminalRefusal::Older("0.159.9".into()))
        );
        assert_eq!(
            check("codex-cli 0.163.0", "Usage: codex [OPTIONS] [PROMPT]"),
            Err(TerminalRefusal::MissingOptions("0.163.0".into()))
        );
        for unreadable in [
            "",
            "0.162.1",
            "codex 0.162.1",
            "codex-cli 0.162",
            "codex-cli 0.162.1.4",
            "codex-cli 0.162.x",
            "codex-cli 0.162.1-",
            "codex-cli 0.162.1-al pha",
            "codex-cli 99999999999.0.0",
            "codex-cli 0.162.1 extra",
        ] {
            assert_eq!(
                check(unreadable, help),
                Err(TerminalRefusal::UnknownVersion),
                "{unreadable:?}"
            );
        }
        let long = format!("codex-cli 0.162.1-{}", "a".repeat(64));
        assert_eq!(check(&long, help), Err(TerminalRefusal::UnknownVersion));
    }

    #[test]
    fn review_capability_stages_share_one_total_deadline() {
        let dir = tempfile::tempdir().unwrap();
        let fake = dir.path().join("codex");
        let known = "case \"$1\" in --version) /bin/sleep 0.2; echo 'codex-cli 0.160.0';; --help) echo '--no-daemon --config [PROMPT]';; features) echo 'hooks stable true';; esac";
        // Logical slow-success budget coverage is above. The real-process
        // success control does not spend most of its budget sleeping.
        let prompt = known.replace("/bin/sleep 0.2; ", "");
        std::fs::write(&fake, format!("#!/bin/sh\n{prompt}\n")).unwrap();
        std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o700)).unwrap();
        assert!(
            supported(&fake),
            "the real capability contract is supported"
        );
        let all_slow = known.replace("case", "/bin/sleep 0.2; case");
        std::fs::write(&fake, format!("#!/bin/sh\n{all_slow}\n")).unwrap();
        assert!(
            supported(&fake),
            "three successful cold probes retain hooks"
        );
        std::fs::write(&fake, "#!/bin/sh\n/bin/sleep 3\n").unwrap();
        let start = Instant::now();
        assert!(!supported(&fake));
        assert!(start.elapsed() < Duration::from_secs(3));
    }
}
