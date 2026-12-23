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

// The structured hook contract needs a Codex of 0.160.0 or later which
// accepts the options Atlas passes and whose hooks feature is stable, so
// a Codex update keeps it. Hook payloads were checked against 0.160.0, 0.162.1
// and 0.169.0's source (see `scripts/check_codex_hooks_upstream.py`); anything the
// helper can't read is dropped, never guessed. These probes never start an
// agent or change its configuration.
pub fn supported(program: &Path) -> bool {
    supported_checked(program, || true)
}
/// PL2: Codex's own settings, where its hooks are turned on or off (`features
/// list` reports them): a cached answer is asked again when they change.
fn config_files() -> Vec<std::path::PathBuf> {
    let home = std::env::var_os("CODEX_HOME")
        .map(std::path::PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| std::path::Path::new(&h).join(".codex")));
    home.map(|h| vec![h.join("config.toml")])
        .unwrap_or_default()
}
pub fn supported_checked(program: &Path, validate: impl Fn() -> bool) -> bool {
    // PL2: the probes once per binary (`probe_cache`); the checks every time.
    validate()
        && crate::probe_cache::remembered_with("codex.hooks", program, &config_files(), || {
            let deadline = Instant::now() + CAPABILITY_BUDGET;
            supported_with_probes(program, &validate, deadline, probe)
        })
}
/// The oldest Codex whose launch Atlas has checked. Newer versions are
/// accepted while they still accept the options Atlas passes, so a Codex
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

// Codex may hide --no-daemon from help. Pass it before --help so the
// parser checks the flag without starting an interactive session.
const FOREGROUND_HELP: &[&str] = &["--no-daemon", "--help"];

/// Prompt submission and foreground ownership do not require hook observation.
/// Versions without the checked options remain manual terminal launches.
pub fn terminal_supported_checked(program: &Path, validate: impl Fn() -> bool) -> bool {
    // PL2: the probes once per binary (`probe_cache`); the checks every time.
    validate()
        && crate::probe_cache::remembered("codex.terminal", program, || {
            terminal_with_probes(
                program,
                &validate,
                Instant::now() + Duration::from_millis(450),
                probe,
            )
            .is_ok()
        })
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
    if !run_probe(program, FOREGROUND_HELP, deadline).is_some_and(|s| s.contains("[PROMPT]")) {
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
        && run_probe(program, FOREGROUND_HELP, deadline)
            .is_some_and(|s| s.contains("--config") && s.contains("[PROMPT]"))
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
    // Codex 0.180.0 lists more than 16 KiB of features. Keep the larger
    // allowance specific to that probe.
    let output_limit = if args == ["features", "list"] {
        32 * 1024
    } else {
        16 * 1024
    };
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
        if bytes.len() > output_limit || Instant::now() >= deadline {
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
                        if bytes.len() > output_limit {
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

#[derive(Clone, Serialize, Deserialize)]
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
    /// N11: on a root SessionStart from `/clear` or `/resume` only, its
    /// source: the task moved to this packet's thread.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    moved: Option<String>,
    /// XP4: on an `Outside` packet, the imported project and checkout holding
    /// its file (`file` is then relative to that checkout).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    place: Option<crate::place::PlaceRef>,
    /// XP8: a shell read or search of a file in one of the task's copies.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    copy: Option<String>,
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
            moved: None,
            place: None,
            copy: None,
        }
    }
    fn valid(&self) -> bool {
        if self.event == "Choice" {
            return self.valid_choice();
        }
        // XP4: a read, search or edit of a file in another imported project, with
        // its place; a place on no other packet.
        if self.event == "Outside" {
            return !self.unreadable
                && safe_id(&self.owner, 128)
                && safe_id(&self.thread, 128)
                && crate::outside::valid(&self.tool)
                && self
                    .file
                    .as_ref()
                    .is_some_and(|f| crate::activity::safe_file_id(f))
                && self
                    .place
                    .as_ref()
                    .is_some_and(crate::place::PlaceRef::valid)
                && self.call.as_ref().is_some_and(|s| safe_id(s, 512))
                && self.turn.as_ref().is_some_and(|s| safe_id(s, 128))
                && (self.actor.is_empty() || safe_id(&self.actor, 256))
                && !self.root_start
                && !self.failed
                && self.text.is_none()
                && self.moved.is_none();
        }
        if self.place.is_some()
            || self.copy.as_ref().is_some_and(|copy| {
                !safe_id(copy, 128) || !SHELL_EVENTS.contains(&self.event.as_str())
            })
        {
            return false;
        }
        if self.moved.as_deref().is_some_and(|source| {
            crate::conversation::conversation_source(Some(source)).is_none()
                || self.event != "SessionStart"
                || !self.root_start
                || !self.actor.is_empty()
                || self.unreadable
        }) {
            return false;
        }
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
    /// PN3: as in `provider::waiting`.
    order: u64,
    asked: u16,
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
    /// XP8: the task's copies, each a writable working folder (`--add-dir`).
    add_dirs: Vec<std::path::PathBuf>,
    answers: crate::provider::waiting::Answers,
}
impl Observer {
    pub fn new(owner: &str, workspace: &Path) -> Result<Self> {
        let directory = crate::private_tmp::Folder::create("atlas-codex-")?;
        let socket = UnixDatagram::bind(directory.path().join("events.sock"))?;
        socket.set_nonblocking(true)?;
        Ok(Self {
            add_dirs: Vec::new(),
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
            answers: Default::default(),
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
    /// XP8: the task's copies as working folders.
    pub fn add_dirs(&mut self, folders: Vec<std::path::PathBuf>) {
        self.add_dirs = folders;
    }
    pub fn hook_args(&self) -> Result<Vec<String>> {
        let command = toml::Value::String(HOOK_COMMAND.into()).to_string();
        let mut args = vec!["--no-daemon".into()];
        // XP8: `--add-dir` once per copy (`codex resume` takes it after `resume`).
        for folder in &self.add_dirs {
            args.extend(["--add-dir".into(), folder.to_string_lossy().into_owned()]);
        }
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
        // PL6: its thread's title on Noon's terminal (where Noon reads it).
        args.extend(crate::agent_title::codex_args());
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
        let mut result: Vec<_> = self.answers.state().map(Update::State).collect();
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
                place: None,
                copy: None,
            }));
        }
        out
    }
    /// N11: the task's terminal started another conversation (`/clear`,
    /// `/resume`): its hooks follow that thread, nothing of the last one stays
    /// pending, and Codex waits at its prompt.
    fn moved_to(&mut self, p: Packet) -> Vec<Update> {
        self.thread = Some(p.thread.clone());
        self.turn = None;
        self.seen_turns.clear();
        self.closed = true;
        self.active.clear();
        self.uncorrelated.clear();
        self.pending.clear();
        self.recent.clear();
        self.gap = false;
        self.gap_reported = false;
        let mut out = vec![Update::Activity(ClaudeActivity {
            kind: crate::conversation::KIND.into(),
            value: p.moved.unwrap_or_default(),
            file_id: None,
            actor_id: None,
            call_id: None,
            text: None,
            place: None,
            copy: None,
        })];
        if self.state != "ready" {
            self.state = "ready".into();
            out.push(Update::State(self.state.clone()));
        }
        out
    }
    fn accept(&mut self, p: Packet) -> Vec<Update> {
        if !p.valid() || p.owner != self.owner {
            return vec![];
        }
        // `agent_choice`: the task's own thread only; never a change of state.
        if p.event == "Choice" {
            if self.thread.as_ref() != Some(&p.thread) {
                return vec![];
            }
            return vec![Update::Choice {
                kind: p.tool,
                value: p.text.unwrap_or_default(),
            }];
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
                place: None,
                copy: None,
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
        } else if p.moved.is_some() && self.thread.as_ref() != Some(&p.thread) {
            return self.moved_to(p);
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
                        place: None,
                        copy: None,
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
        if p.event == "Outside" {
            // XP4: attribution only, like a shell read.
            return vec![Update::Activity(ClaudeActivity {
                kind: crate::outside::KIND.into(),
                value: p.tool,
                file_id: p.file,
                actor_id: (!p.actor.is_empty()).then_some(p.actor),
                call_id: p.call,
                text: None,
                place: p.place,
                copy: None,
            })];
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
                place: None,
                copy: p.copy,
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
                    let order = self.answers.order();
                    let pending = self.pending.entry(key).or_default();
                    if pending.asked == 0 {
                        pending.order = order;
                    }
                    pending.asked = pending.asked.saturating_add(1);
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
                place: None,
                copy: None,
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
                place: None,
                copy: None,
            }));
        }
        if self.state != previous {
            out.push(Update::State(self.state.clone()));
        }
        out
    }
}

mod hook;
mod typed;
pub use hook::forward_hook;
#[cfg(test)]
use hook::{read_hook, PAYLOAD_LIMIT};

#[cfg(test)]
mod tests;
