//! Observe Claude's documented hooks without parsing terminal text or changing
//! permission decisions. A session-only plugin leaves user settings untouched.
use anyhow::{bail, Context, Result};
use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    io::Read,
    os::unix::{ffi::OsStrExt, net::UnixDatagram},
    path::{Component, Path},
    time::{Duration, Instant},
};

const TRACKING_LIMIT: usize = 256;
// Darwin's default local datagram maximum is 2 KiB. Keep status/correlation even
// when an unusually long file identity cannot fit in that envelope.
const PACKET_BYTES: usize = 2048;

/// Register the additional hook from the version whose contract we inspected,
/// 2.1.289, onward, so a Claude Code update keeps it. Older or unreadable
/// versions keep the existing observer; a probe failure never prevents the
/// terminal from starting. No model request or settings mutation.
pub fn batch_supported(program: &Path) -> bool {
    crate::codex::probe(
        program,
        &["--version"],
        Instant::now() + Duration::from_millis(450),
    )
    .and_then(|s| claude_version(&s))
    .is_some_and(|version| version >= (2, 1, 289))
}

/// `X.Y.Z (Claude Code)` as numbers.
fn claude_version(output: &str) -> Option<(u64, u64, u64)> {
    let text = output.trim().strip_suffix(" (Claude Code)")?;
    let mut parts = text.split('.').map(|part| {
        (!part.is_empty() && part.len() <= 9 && part.bytes().all(|b| b.is_ascii_digit()))
            .then(|| part.parse::<u64>().ok())
            .flatten()
    });
    let version = (parts.next()??, parts.next()??, parts.next()??);
    parts.next().is_none().then_some(version)
}

pub fn safe_id(value: &str, limit: usize) -> bool {
    !value.is_empty()
        && value.len() <= limit
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_-.:".contains(&b))
}
pub fn safe_tool(value: &str) -> bool {
    safe_id(value, 128)
}

/// Only documented categories leave the hook process, never API error text.
pub fn failure_kind(value: &str) -> &str {
    match value {
        "rate_limit"
        | "overloaded"
        | "authentication_failed"
        | "oauth_org_not_allowed"
        | "account_on_hold"
        | "billing_error"
        | "invalid_request"
        | "model_not_found"
        | "server_error"
        | "max_output_tokens"
        | "cloud_credential_error" => value,
        _ => "unknown",
    }
}

/// Metadata only; never contains tool inputs, outputs, prompts or absolute paths.
#[derive(Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct ClaudeActivity {
    pub kind: String,
    pub value: String,
    pub file_id: Option<String>,
    pub actor_id: Option<String>,
    pub call_id: Option<String>,
    /// AC2: an `advice` record's text (Noon's own words to the agent).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
}
pub enum Update {
    State(String),
    Activity(ClaudeActivity),
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct HookEvent {
    session_id: String,
    event: String,
    tool: String,
    actor: String,
    call_id: Option<String>,
    #[serde(default)]
    file_id: Option<String>,
    #[serde(default)]
    successful: bool,
    /// On a root Stop only: how many agents Claude reports still running in the
    /// background (`background_tasks` of type subagent or workflow, running or
    /// pending). The turn has ended but the task's work has not.
    #[serde(default, skip_serializing_if = "is_zero")]
    background: u16,
    /// On a root Stop only: how many commands Claude reports still running in the
    /// background (`background_tasks` of type shell or monitor, running or pending).
    /// The reply has ended; Claude wakes the main agent when they finish.
    #[serde(default, skip_serializing_if = "is_zero")]
    commands: u16,
    /// AC2: on an `advice` packet only, what the agent was told (a brief, a
    /// delta or a note), at most `ADVICE_CHARS` characters.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    text: Option<String>,
}
fn is_zero(value: &u16) -> bool {
    *value == 0
}
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
enum RequestKey {
    Call(String, String),
    Tool(String, String),
    Notification(String),
}
impl RequestKey {
    fn actor(&self) -> &str {
        match self {
            Self::Call(actor, _) | Self::Tool(actor, _) | Self::Notification(actor) => actor,
        }
    }
}
struct PendingRequest {
    state: &'static str,
    candidates: BTreeSet<String>,
}
pub struct ClaudeObserver {
    directory: crate::private_tmp::Folder,
    /// AC4: Noon's MCP server, declared to Claude Code (`--mcp-config`).
    mcp_config: Option<std::path::PathBuf>,
    socket: UnixDatagram,
    id: String,
    state: String,
    pending: BTreeMap<RequestKey, PendingRequest>,
    active_tools: BTreeMap<(String, String), String>,
    recent: VecDeque<(String, String, String, String)>,
    untracked_attention: Option<&'static str>,
    tracking_gap: bool,
    failed_turn: bool,
    /// The last root turn ended with agents still running in the background.
    background: bool,
    /// Commands the last root Stop reported still running.
    commands: u16,
    /// Commands that were running when the current turn started (a dev server the
    /// user moved on from): only more than these hold a reply.
    settled_commands: u16,
    /// The baseline before a prompt that followed a held reply, restored if that
    /// prompt turns out to be Claude waking the agent because a command ended.
    unsettled: Option<u16>,
}
impl ClaudeObserver {
    pub fn new(id: &str, workspace: &Path, observe_batches: bool) -> Result<Self> {
        // macOS Unix socket paths are limited to 104 bytes; private short /tmp path.
        let directory = crate::private_tmp::Folder::create("atlas-hooks-")?;
        let endpoint = directory.path().join("events.sock");
        let socket = UnixDatagram::bind(&endpoint)?;
        socket.set_nonblocking(true)?;
        let executable = std::env::current_exe()?;
        let quote = |s: &str| format!("'{}'", s.replace('\'', "'\\''"));
        let command = format!(
            "{} claude-event {} {} {}",
            quote(&executable.to_string_lossy()),
            quote(&endpoint.to_string_lossy()),
            quote(id),
            quote(&workspace.to_string_lossy())
        );
        let mut hooks = serde_json::Map::new();
        for event in [
            "SessionStart",
            "UserPromptSubmit",
            "PreToolUse",
            "PermissionRequest",
            "PostToolUse",
            "PostToolUseFailure",
            "Notification",
            "Stop",
            "StopFailure",
        ] {
            let matcher = if event == "Notification" {
                "permission_prompt|idle_prompt|elicitation_dialog|elicitation_url_dialog"
            } else {
                ""
            };
            hooks.insert(event.into(), json!([{"matcher":matcher,"hooks":[{"type":"command","command":command,"timeout":2}]}]));
        }
        if observe_batches {
            hooks.insert(
                "PostToolBatch".into(),
                json!([{"hooks":[{"type":"command","command":command,"timeout":2}]}]),
            );
        }
        std::fs::create_dir(directory.path().join(".claude-plugin"))?;
        std::fs::create_dir(directory.path().join("hooks"))?;
        std::fs::write(
            directory.path().join(".claude-plugin/plugin.json"),
            serde_json::to_vec(
                &json!({"name":"atlas-observer","version":"0.1.0","description":"Local Atlas session status"}),
            )?,
        )?;
        std::fs::write(
            directory.path().join("hooks/hooks.json"),
            serde_json::to_vec(&json!({"hooks":hooks}))?,
        )?;
        Ok(Self {
            directory,
            mcp_config: None,
            socket,
            id: id.into(),
            state: "connecting".into(),
            pending: BTreeMap::new(),
            active_tools: BTreeMap::new(),
            recent: VecDeque::new(),
            untracked_attention: None,
            tracking_gap: false,
            failed_turn: false,
            background: false,
            commands: 0,
            settled_commands: 0,
            unsettled: None,
        })
    }
    /// AC4: declares Noon's read-only MCP server for this task (`mcp.json`
    /// beside the hooks), its tools pre-approved in `args` and `resume_args`.
    /// Never `--strict-mcp-config`: the user's own servers stay.
    pub fn declare(&mut self, data: &Path, project: &str) -> Result<()> {
        let path = self.directory.path().join("mcp.json");
        let server = crate::agents::mcp::declaration(
            data,
            project,
            &self.id,
            &self.directory.path().join("events.sock"),
            "claude",
        )?;
        std::fs::write(
            &path,
            serde_json::to_vec(&json!({"mcpServers": {"noon": server}}))?,
        )?;
        self.mcp_config = Some(path);
        Ok(())
    }
    /// `--mcp-config <file> --allowedTools mcp__noon__*` once declared.
    fn declared(&self) -> Vec<String> {
        match &self.mcp_config {
            Some(path) => vec![
                "--mcp-config".into(),
                path.to_string_lossy().into_owned(),
                "--allowedTools".into(),
                crate::agents::mcp::ALLOWED.into(),
            ],
            None => Vec::new(),
        }
    }
    pub fn args(&self, prompt: &str) -> Vec<String> {
        let mut args = vec![
            "--plugin-dir".into(),
            self.directory.path().to_string_lossy().into_owned(),
            "--session-id".into(),
            self.id.clone(),
        ];
        args.extend(self.declared());
        args.extend(["--".into(), prompt.into()]);
        args
    }
    /// Continues the conversation this observer's session id names.
    pub fn resume_args(&self) -> Vec<String> {
        let mut args = vec![
            "--plugin-dir".into(),
            self.directory.path().to_string_lossy().into_owned(),
        ];
        args.extend(self.declared());
        args.extend(["--resume".into(), self.id.clone()]);
        args
    }
    pub fn poll(&mut self) -> Vec<Update> {
        let mut updates = Vec::new();
        // An extra byte makes oversized/truncated datagrams unambiguously invalid.
        let mut bytes = [0; PACKET_BYTES + 1];
        for _ in 0..16 {
            match self.socket.recv(&mut bytes) {
                Ok(n) => {
                    if n > PACKET_BYTES {
                        continue;
                    }
                    if let Ok(event) = serde_json::from_slice::<HookEvent>(&bytes[..n]) {
                        // AC2: advice, like a shell read, is a record only: it
                        // never changes the task's state or tool tracking.
                        let record_only = shell_event(&event)
                            || event.event == "advice"
                            || event.event == "asked"
                            || event.event == "Outside";
                        if event.session_id != self.id
                            || !valid_packet(&event)
                            || (!record_only && self.duplicate(&event))
                        {
                            continue;
                        }
                        if let Some(activity) = activity_for(&event) {
                            updates.push(Update::Activity(activity));
                        }
                        if record_only {
                            continue;
                        }
                        let previous = self.state.clone();
                        let had_gap = self.tracking_gap;
                        self.reduce(event);
                        if self.tracking_gap && !had_gap {
                            updates.push(Update::Activity(ClaudeActivity {
                                kind: "observer_gap".into(),
                                value: "tracking_limit".into(),
                                file_id: None,
                                actor_id: None,
                                call_id: None,
                                text: None,
                            }));
                        }
                        if self.state != previous {
                            updates.push(Update::State(self.state.clone()));
                        }
                    }
                }
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => break,
                // Advisory observation failures must never terminate the PTY owner.
                Err(_) => break,
            }
        }
        updates
    }
    fn duplicate(&mut self, event: &HookEvent) -> bool {
        let Some(id) = &event.call_id else {
            return false;
        };
        let key = (
            event.actor.clone(),
            id.clone(),
            event.event.clone(),
            event.tool.clone(),
        );
        if self.recent.contains(&key) {
            return true;
        }
        if self.recent.len() == TRACKING_LIMIT {
            self.recent.pop_front();
        }
        self.recent.push_back(key);
        false
    }
    fn reduce(&mut self, event: HookEvent) {
        let root = event.actor.is_empty();
        if self.failed_turn && !(root && event.event == "UserPromptSubmit") {
            // Keep late callbacks out of the pending/overflow paths too: those
            // can return before the final state reduction below.
            return;
        }
        let notification = RequestKey::Notification(event.actor.clone());
        match event.event.as_str() {
            "SessionStart" if root && self.state == "connecting" => self.state = "ready".into(),
            "UserPromptSubmit" if root => {
                self.failed_turn = false;
                self.recent.clear();
                // The user moves on from the commands still running, unless this
                // is Claude waking the agent: after background agents it usually
                // is; after a held reply, the next Stop tells (`commands_held`).
                self.unsettled = None;
                if !self.background {
                    if self.state == "background" {
                        self.unsettled = Some(self.settled_commands);
                    }
                    self.settled_commands = self.commands;
                }
                if self.background {
                    // Background agents from the last turn may still be waiting
                    // for an answer (this prompt is often Claude waking the main
                    // agent because one of them finished): keep their requests.
                    self.pending.retain(|key, _| !key.actor().is_empty());
                    self.active_tools.retain(|(actor, _), _| !actor.is_empty());
                } else {
                    self.pending.clear();
                    self.active_tools.clear();
                    self.untracked_attention = None;
                    self.tracking_gap = false;
                }
                self.state = "working".into();
            }
            "PermissionRequest" => {
                let state = if event.tool == "AskUserQuestion" {
                    "input"
                } else {
                    "approval"
                };
                if self.pending.len() >= TRACKING_LIMIT {
                    self.overflow_attention(state);
                    return;
                }
                let (key, candidates) = if let Some(id) = &event.call_id {
                    (
                        RequestKey::Call(event.actor.clone(), id.clone()),
                        BTreeSet::new(),
                    )
                } else {
                    // PermissionRequest omits tool_use_id. Retain all matching in-flight
                    // candidates rather than clearing attention on an unrelated completion.
                    let candidates = self
                        .active_tools
                        .iter()
                        .filter_map(|((actor, id), tool)| {
                            (actor == &event.actor && tool == &event.tool).then_some(id.clone())
                        })
                        .collect();
                    (
                        RequestKey::Tool(event.actor.clone(), event.tool.clone()),
                        candidates,
                    )
                };
                self.pending.remove(&notification);
                let pending = self.pending.entry(key).or_insert(PendingRequest {
                    state,
                    candidates: BTreeSet::new(),
                });
                pending.state = state;
                pending.candidates.extend(candidates);
            }
            "PreToolUse" => {
                if let Some(id) = &event.call_id {
                    if self.active_tools.len() < TRACKING_LIMIT {
                        self.active_tools
                            .insert((event.actor.clone(), id.clone()), event.tool.clone());
                    } else {
                        self.tracking_gap = true;
                    }
                }
                if event.tool == "AskUserQuestion" {
                    if self.pending.len() >= TRACKING_LIMIT {
                        self.overflow_attention("input");
                        return;
                    }
                    let key = event
                        .call_id
                        .as_ref()
                        .map(|id| RequestKey::Call(event.actor.clone(), id.clone()))
                        .unwrap_or_else(|| {
                            RequestKey::Tool(event.actor.clone(), event.tool.clone())
                        });
                    self.pending.remove(&notification);
                    self.pending.insert(
                        key,
                        PendingRequest {
                            state: "input",
                            candidates: BTreeSet::new(),
                        },
                    );
                }
            }
            "PostToolBatch" => {
                // A batch is completion evidence only for its exact actor,
                // call and tool. Never infer success or clear generic attention,
                // unknown candidates, other tools, or concurrent child requests.
                if let Some(id) = &event.call_id {
                    let key = (event.actor.clone(), id.clone());
                    if self.active_tools.get(&key) == Some(&event.tool) {
                        self.active_tools.remove(&key);
                        let mut resolved = self
                            .pending
                            .remove(&RequestKey::Call(event.actor.clone(), id.clone()))
                            .is_some();
                        let tool_key = RequestKey::Tool(event.actor.clone(), event.tool.clone());
                        if let Some(pending) = self.pending.get_mut(&tool_key) {
                            let matched = pending.candidates.remove(id);
                            if matched && pending.candidates.is_empty() && !self.tracking_gap {
                                self.pending.remove(&tool_key);
                                resolved = true;
                            }
                        }
                        if root || resolved {
                            self.state = "working".into();
                        }
                    }
                }
            }
            "PostToolUse" | "PostToolUseFailure" => {
                let mut resolved = self.pending.remove(&notification).is_some();
                if let Some(id) = &event.call_id {
                    self.active_tools.remove(&(event.actor.clone(), id.clone()));
                    resolved |= self
                        .pending
                        .remove(&RequestKey::Call(event.actor.clone(), id.clone()))
                        .is_some();
                }
                let tool_key = RequestKey::Tool(event.actor.clone(), event.tool.clone());
                if let Some(pending) = self.pending.get_mut(&tool_key) {
                    if let Some(id) = &event.call_id {
                        pending.candidates.remove(id);
                    }
                    if pending.candidates.is_empty() && !self.tracking_gap {
                        self.pending.remove(&tool_key);
                        resolved = true;
                    }
                }
                if root || resolved {
                    self.state = "working".into();
                }
            }
            "permission_prompt" => {
                // A generic delayed notification cannot reclassify an identified question.
                if !self.pending.keys().any(|key| key.actor() == event.actor) {
                    if self.pending.len() >= TRACKING_LIMIT {
                        self.overflow_attention("approval");
                    } else {
                        self.pending.insert(
                            notification,
                            PendingRequest {
                                state: "approval",
                                candidates: BTreeSet::new(),
                            },
                        );
                    }
                }
            }
            "elicitation_dialog" | "elicitation_url_dialog" => {
                if self.pending.len() >= TRACKING_LIMIT {
                    self.overflow_attention("input");
                    return;
                }
                self.pending.insert(
                    notification,
                    PendingRequest {
                        state: "input",
                        candidates: BTreeSet::new(),
                    },
                );
            }
            "Stop" if root && event.background > 0 => {
                // The main agent's reply ended, but agents it started still run
                // in the background. The task is still working: no "Response
                // finished" and no attention. Only the root's own requests are
                // settled; a background agent's approval or question stays
                // (it wins below), and an untracked one stays shown. When the
                // last one ends, Claude wakes the main agent (a root prompt),
                // whose next Stop reports what is still running.
                self.pending.retain(|key, _| !key.actor().is_empty());
                self.active_tools.retain(|(actor, _), _| !actor.is_empty());
                self.background = true;
                self.commands_held(event.commands);
                self.state = "working".into();
            }
            "Stop" if root => {
                self.background = false;
                self.pending.clear();
                self.active_tools.clear();
                self.untracked_attention = None;
                self.tracking_gap = false;
                // A reply that leaves commands running (tests, a build, a dev
                // server) is not finished work: "Running in background", with no
                // attention. Claude wakes the main agent when the last one ends.
                self.state = if self.commands_held(event.commands) {
                    "background"
                } else {
                    "review"
                }
                .into();
            }
            "StopFailure" if root => {
                self.background = false;
                self.pending.clear();
                self.active_tools.clear();
                self.untracked_attention = None;
                self.tracking_gap = false;
                self.failed_turn = true;
            }
            "idle_prompt" if root && matches!(self.state.as_str(), "ready" | "review") => {}
            _ => {}
        }
        if self.failed_turn {
            // Delayed tool/idle hooks must not revive a failed turn. The PTY
            // stays available; only a new root prompt clears the failure.
            self.state = "error".into();
        } else if self.untracked_attention == Some("approval")
            || self
                .pending
                .values()
                .any(|request| request.state == "approval")
        {
            self.state = "approval".into();
        } else if !self.pending.is_empty() || self.untracked_attention.is_some() {
            self.state = "input".into();
        }
    }
    /// Records the commands a root Stop reports still running; true when more run
    /// than when this turn started, so they hold its reply. Ones that were already
    /// running (a dev server from an earlier turn) don't, so each later reply
    /// finishes as usual; ones that ended make room for new ones. Fewer than at the
    /// held reply before means Claude woke the agent because one ended: the rest
    /// still hold.
    fn commands_held(&mut self, commands: u16) -> bool {
        if let Some(previous) = self.unsettled.take() {
            if commands < self.commands {
                self.settled_commands = previous;
            }
        }
        self.settled_commands = self.settled_commands.min(commands);
        self.commands = commands;
        commands > self.settled_commands
    }
    fn overflow_attention(&mut self, state: &'static str) {
        self.tracking_gap = true;
        self.untracked_attention = Some(
            if self.untracked_attention == Some("approval") || state == "approval" {
                "approval"
            } else {
                "input"
            },
        );
        self.state = if self.untracked_attention == Some("approval")
            || self.pending.values().any(|p| p.state == "approval")
        {
            "approval"
        } else {
            "input"
        }
        .into();
    }
}

/// AC2: an advice packet's text is at most this many characters.
pub const ADVICE_CHARS: usize = 600;

fn valid_packet(event: &HookEvent) -> bool {
    if event.event == "asked" {
        // AC3: the agent asked one of Noon's tools (the MCP server's packet).
        return crate::agents::tools::is_tool(&event.tool)
            && (event.tool == "noon_file" || event.file_id.is_none())
            && event.text.is_none()
            && event.actor.is_empty()
            && event.call_id.is_none()
            && !event.successful
            && event.background == 0
            && event.commands == 0
            && event
                .file_id
                .as_ref()
                .is_none_or(|id| crate::activity::safe_file_id(id));
    }
    if event.event == "advice" {
        // What the hook told the agent: a brief or delta, or a note on a file.
        return matches!(event.tool.as_str(), "brief" | "delta" | "note")
            && event
                .text
                .as_ref()
                .is_some_and(|t| !t.is_empty() && t.chars().count() <= ADVICE_CHARS)
            && (event.tool == "note") == event.file_id.is_some()
            && event.actor.is_empty()
            && event.call_id.is_none()
            && !event.successful
            && event.background == 0
            && event.commands == 0
            && event
                .file_id
                .as_ref()
                .is_none_or(|id| crate::activity::safe_file_id(id));
    }
    event.text.is_none()
        && matches!(
            event.event.as_str(),
            "SessionStart"
                | "UserPromptSubmit"
                | "PreToolUse"
                | "PermissionRequest"
                | "PostToolUse"
                | "PostToolUseFailure"
                | "PostToolBatch"
                | "ShellRead"
                | "ShellSearch"
                | "Outside"
                | "Stop"
                | "StopFailure"
                | "permission_prompt"
                | "idle_prompt"
                | "elicitation_dialog"
                | "elicitation_url_dialog"
        )
        && (if event.event == "StopFailure" {
            event.tool == failure_kind(&event.tool)
        } else if matches!(
            event.event.as_str(),
            "PreToolUse"
                | "PermissionRequest"
                | "PostToolUse"
                | "PostToolUseFailure"
                | "PostToolBatch"
                | "ShellRead"
                | "ShellSearch"
        ) {
            safe_tool(&event.tool)
        } else {
            event.tool.is_empty() || safe_tool(&event.tool)
        })
        && (event.event != "PostToolBatch"
            || (event.call_id.is_some() && event.file_id.is_none() && !event.successful))
        && (!shell_event(event) || (event.file_id.is_some() && event.successful))
        && (event.event != "Outside"
            || (crate::outside::valid(&event.tool) && event.file_id.is_none() && event.successful))
        && (event.actor.is_empty() || safe_id(&event.actor, 256))
        && (event.background == 0 || (event.event == "Stop" && event.actor.is_empty()))
        && (event.commands == 0 || (event.event == "Stop" && event.actor.is_empty()))
        && event.call_id.as_ref().is_none_or(|id| safe_id(id, 512))
        && event
            .file_id
            .as_ref()
            .is_none_or(|id| crate::activity::safe_file_id(id))
}

/// A file a finished shell command read or searched (`shell_reads`); it follows the
/// command's own PostToolUse and never changes the session's state.
fn shell_event(event: &HookEvent) -> bool {
    matches!(event.event.as_str(), "ShellRead" | "ShellSearch")
}

fn activity_for(event: &HookEvent) -> Option<ClaudeActivity> {
    let kind = match event.event.as_str() {
        "StopFailure" => "turn_failed",
        "PreToolUse" if event.tool == "AskUserQuestion" => "input_requested",
        "PreToolUse" => "tool_started",
        "PermissionRequest" if event.tool == "AskUserQuestion" => "input_requested",
        "PermissionRequest" => "approval_requested",
        "permission_prompt" => "attention_notification",
        "elicitation_dialog" | "elicitation_url_dialog" => "input_requested",
        "PostToolUseFailure" => "tool_failed",
        "PostToolUse" if !event.successful => "tool_failed",
        "PostToolUse" => match event.tool.as_str() {
            "Read" => "read",
            "Edit" | "Write" => "edit",
            "Grep" | "Glob" => "search",
            _ => "tool_finished",
        },
        "ShellRead" => "read",
        "ShellSearch" => "search",
        "Outside" => crate::outside::KIND,
        "advice" => "advice",
        "asked" => "asked",
        _ => return None,
    };
    Some(ClaudeActivity {
        kind: kind.into(),
        value: if kind == "attention_notification" {
            event.event.clone()
        } else if event.tool.is_empty() {
            "Notification".into()
        } else {
            event.tool.clone()
        },
        file_id: if matches!(kind, "read" | "search" | "edit" | "advice" | "asked") {
            event.file_id.clone()
        } else {
            None
        },
        actor_id: (!event.actor.is_empty()).then(|| event.actor.clone()),
        call_id: event.call_id.clone(),
        text: event.text.clone(),
    })
}

/// Only exact regular files, with no symlink components, establish file attribution.
/// Search directories, absent files and paths outside the ISO workspace stay unscoped.
pub(crate) fn file_identity(workspace: &Path, path: &Path) -> Option<String> {
    if !path.is_absolute()
        || path.as_os_str().as_bytes().len() > 4096
        || path
            .as_os_str()
            .as_bytes()
            .split(|b| *b == b'/')
            .any(|c| c == b".." || c == b".")
    {
        return None;
    }
    let root = workspace.canonicalize().ok()?;
    let relative = path
        .strip_prefix(workspace)
        .or_else(|_| path.strip_prefix(&root))
        .ok()?;
    let raw = relative.as_os_str().as_bytes();
    if raw.is_empty()
        || raw.len() > 2048
        || raw
            .split(|b| *b == b'/')
            .any(|s| s.eq_ignore_ascii_case(b".git"))
    {
        return None;
    }
    let mut checked = root.clone();
    for component in relative.components() {
        if !matches!(component, Component::Normal(_)) {
            return None;
        }
        checked.push(component);
        if std::fs::symlink_metadata(&checked)
            .ok()?
            .file_type()
            .is_symlink()
        {
            return None;
        }
    }
    if !std::fs::metadata(&checked).ok()?.is_file() || checked.canonicalize().ok()? != checked {
        return None;
    }
    Some(
        base64::engine::general_purpose::STANDARD
            .encode(checked.strip_prefix(&root).ok()?.as_os_str().as_bytes()),
    )
}
pub fn forward_hook() -> Result<()> {
    let args: Vec<_> = std::env::args().collect();
    if args.len() != 5 {
        bail!("invalid hook arguments");
    }
    let mut bytes = Vec::new();
    std::io::stdin()
        .take(1024 * 1024 + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() > 1024 * 1024 {
        bail!("hook exceeds input limit");
    }
    let value: Value = serde_json::from_slice(&bytes)?;
    if value["session_id"].as_str() != Some(&args[3]) {
        return Ok(());
    }
    let event = value["hook_event_name"]
        .as_str()
        .context("missing hook event")?;
    let name = if event == "Notification" {
        value["notification_type"].as_str().unwrap_or("")
    } else {
        event
    };
    let agent = match value.get("agent_id") {
        None | Some(Value::Null) => "",
        Some(Value::String(id)) => id.as_str(),
        // A malformed child identity must never become a root event.
        _ => return Ok(()),
    };
    if event == "PostToolBatch" {
        return send_packets(&args[2], batch_packets(&value, &args[3], agent));
    }
    let tool = if event == "StopFailure" {
        failure_kind(value["error"].as_str().unwrap_or(""))
    } else {
        value["tool_name"].as_str().unwrap_or("")
    };
    let call_id = if event == "StopFailure" {
        None
    } else {
        match value.get("tool_use_id") {
            None | Some(Value::Null) => None,
            Some(Value::String(id)) => Some(id.as_str()),
            // Dropping a malformed ID would widen its effect to all calls of
            // this tool, potentially clearing an unrelated approval.
            _ => return Ok(()),
        }
    };
    let successful = event == "PostToolUse"
        && value["tool_response"]["is_error"] != true
        && value["tool_response"]["success"] != false;
    let path = if successful {
        match tool {
            "Read" | "Edit" | "Write" => value["tool_input"]["file_path"].as_str(),
            "Grep" | "Glob" => value["tool_input"]["path"]
                .as_str()
                .or_else(|| value["cwd"].as_str()),
            _ => None,
        }
    } else {
        None
    };
    let packet = HookEvent {
        session_id: args[3].clone(),
        event: name.into(),
        tool: tool.into(),
        actor: agent.into(),
        call_id: call_id.map(str::to_owned),
        successful,
        file_id: path.and_then(|p| file_identity(Path::new(&args[4]), Path::new(p))),
        background: if event == "Stop" && agent.is_empty() {
            background_agents(&value)
        } else {
            0
        },
        commands: if event == "Stop" && agent.is_empty() {
            background_commands(&value)
        } else {
            0
        },
        text: None,
    };
    // N10: a file tool's path in another checkout of this repository.
    let kind = match tool {
        "Read" => "read",
        "Edit" | "Write" => "edit",
        _ => "search",
    };
    let outside = path.filter(|_| packet.file_id.is_none()).and_then(|p| {
        crate::outside::elsewhere_in_repository(
            Path::new(&args[4]),
            value["cwd"].as_str().map(Path::new),
            p,
        )
        .then_some(kind)
    });
    let mut packets = vec![packet];
    if let Some(kind) = outside {
        packets.push(HookEvent {
            session_id: args[3].clone(),
            event: "Outside".into(),
            tool: kind.into(),
            actor: agent.into(),
            call_id: call_id.map(str::to_owned),
            successful: true,
            file_id: None,
            background: 0,
            commands: 0,
            text: None,
        });
    }
    if successful && tool == "Bash" {
        if let Some(command) = value["tool_input"]["command"].as_str() {
            let cwd = value["cwd"].as_str().map(Path::new);
            for (access, file) in crate::shell_reads::files(command, cwd, Path::new(&args[4])) {
                packets.push(HookEvent {
                    session_id: args[3].clone(),
                    event: match access {
                        crate::shell_reads::Access::Read => "ShellRead",
                        crate::shell_reads::Access::Search => "ShellSearch",
                    }
                    .into(),
                    tool: tool.into(),
                    actor: agent.into(),
                    call_id: call_id.map(str::to_owned),
                    successful: true,
                    file_id: Some(file),
                    background: 0,
                    commands: 0,
                    text: None,
                });
            }
        }
    }
    // AC2: what the agent is told, after its own packets: the shell
    // command's plainly read files, or the moment its payload names.
    let shell: Vec<String> = packets
        .iter()
        .filter(|p| p.event == "ShellRead" || p.event == "ShellSearch")
        .filter_map(|p| crate::agents::facts::decode_path(p.file_id.as_deref()?))
        .collect();
    let sent = send_packets(&args[2], packets);
    let moment = if shell.is_empty() {
        crate::agents::hooks::claude_moment(&value, Path::new(&args[4]))
    } else {
        Some(crate::agents::hooks::Moment::Read(shell))
    };
    if let Some(moment) = moment {
        tell(&args[2], &args[3], event, moment);
    }
    sent
}

/// AC2: prints the agent's brief, delta or notes as the hook's one line of
/// output, and records each as an `advice` packet. Nothing on any failure.
fn tell(endpoint: &str, session: &str, event: &str, moment: crate::agents::hooks::Moment) {
    let Some(folder) = Path::new(endpoint).parent() else {
        return;
    };
    let Some(context) = crate::agents::hooks::Context::from_env(session, folder) else {
        return;
    };
    let Some(reply) = crate::agents::hooks::reply(event, moment, &context) else {
        return;
    };
    let packets: Vec<HookEvent> = reply
        .advice
        .iter()
        .map(|advice| HookEvent {
            session_id: session.into(),
            event: "advice".into(),
            tool: advice.kind.into(),
            actor: String::new(),
            call_id: None,
            successful: false,
            file_id: advice
                .path
                .as_deref()
                .map(crate::agents::facts::encode_path),
            background: 0,
            commands: 0,
            text: Some(crate::agents::hooks::packet_text(&advice.text)),
        })
        .collect();
    use std::io::Write as _;
    let mut out = std::io::stdout().lock();
    if writeln!(out, "{}", reply.output)
        .and_then(|_| out.flush())
        .is_ok()
    {
        crate::agents::hooks::remember(&context, &reply);
        let _ = send_packets(endpoint, packets);
    }
}

fn batch_packets(value: &Value, session_id: &str, actor: &str) -> Vec<HookEvent> {
    let Some(calls) = value["tool_calls"].as_array() else {
        return Vec::new();
    };
    calls
        .iter()
        .take(TRACKING_LIMIT)
        .filter_map(|call| {
            let packet = HookEvent {
                session_id: session_id.into(),
                event: "PostToolBatch".into(),
                actor: actor.into(),
                tool: call["tool_name"].as_str()?.into(),
                call_id: Some(call["tool_use_id"].as_str()?.into()),
                file_id: None,
                successful: false,
                background: 0,
                commands: 0,
                text: None,
            };
            valid_packet(&packet).then_some(packet)
        })
        .collect()
}

/// Agents still working in the background when the main agent's turn ends, from the
/// Stop payload's `background_tasks` (Claude Code lists subagents there under their
/// `agent_id`). Shells and monitors are counted apart (`background_commands`);
/// teammates don't count. Absent on older versions: 0.
fn background_agents(value: &Value) -> u16 {
    running_tasks(value, &["subagent", "workflow"])
}

/// Commands still running in the background when the main agent's turn ends: the
/// Stop payload's shells and monitors. Only the count leaves the hook, never the
/// command. Absent on older versions: 0.
fn background_commands(value: &Value) -> u16 {
    running_tasks(value, &["shell", "monitor"])
}

fn running_tasks(value: &Value, types: &[&str]) -> u16 {
    let Some(tasks) = value["background_tasks"].as_array() else {
        return 0;
    };
    let count = tasks
        .iter()
        .filter(|task| {
            task["type"]
                .as_str()
                .is_some_and(|kind| types.contains(&kind))
                && matches!(task["status"].as_str(), Some("running" | "pending"))
        })
        .count();
    u16::try_from(count).unwrap_or(u16::MAX)
}

fn send_packets(endpoint: &str, packets: impl IntoIterator<Item = HookEvent>) -> Result<()> {
    let socket = UnixDatagram::unbound()?;
    socket.connect(endpoint)?;
    // One budget for the whole batch, not 100 ms per call. A dropped suffix
    // leaves outstanding attention conservative; it cannot affect the PTY.
    let deadline = Instant::now() + Duration::from_millis(100);
    for mut packet in packets {
        if !valid_packet(&packet) {
            continue;
        }
        let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
            break;
        };
        socket.set_write_timeout(Some(remaining.max(Duration::from_millis(1))))?;
        let mut bytes = serde_json::to_vec(&packet)?;
        if bytes.len() > PACKET_BYTES {
            packet.file_id = None;
            bytes = serde_json::to_vec(&packet)?;
        }
        if bytes.len() <= PACKET_BYTES && !send_by(deadline, || socket.send(&bytes))? {
            break;
        }
    }
    // No stdout and always exit 0 in main: the observer cannot approve, deny,
    // block, or add instructions to a Claude interaction.
    Ok(())
}

/// Sends one hook datagram before `deadline`, or reports that the time ran out.
/// macOS refuses a datagram (ENOBUFS) instead of waiting when the receiver's
/// 4 KiB buffer is full; the supervisor drains it every 10 ms, so wait briefly.
pub(crate) fn send_by(
    deadline: Instant,
    send: impl Fn() -> std::io::Result<usize>,
) -> std::io::Result<bool> {
    loop {
        match send() {
            Ok(_) => return Ok(true),
            Err(e)
                if e.raw_os_error() == Some(libc::ENOBUFS)
                    || matches!(
                        e.kind(),
                        std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                    ) =>
            {
                if Instant::now() >= deadline {
                    return Ok(false);
                }
                std::thread::sleep(Duration::from_millis(1));
            }
            Err(e) => return Err(e),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    /// N10: work in another checkout is an `outside` record with no file, a
    /// record only; a packet naming a file, or an unknown kind, is refused.
    #[test]
    fn outside_packets_are_records_without_files() {
        let outside = |tool: &str| HookEvent {
            session_id: "fixture".into(),
            event: "Outside".into(),
            tool: tool.into(),
            actor: String::new(),
            call_id: Some("call".into()),
            successful: true,
            file_id: None,
            background: 0,
            commands: 0,
            text: None,
        };
        for kind in ["read", "search", "edit"] {
            assert!(valid_packet(&outside(kind)));
            let activity = activity_for(&outside(kind)).unwrap();
            assert_eq!(
                (activity.kind.as_str(), activity.value.as_str()),
                ("outside", kind)
            );
            assert_eq!(activity.file_id, None);
        }
        assert!(!valid_packet(&outside("Bash")));
        assert!(!valid_packet(&HookEvent {
            file_id: Some("YQ==".into()),
            ..outside("read")
        }));
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        let endpoint = observer
            .directory
            .path()
            .join("events.sock")
            .to_string_lossy()
            .into_owned();
        send_packets(&endpoint, vec![outside("edit")]).unwrap();
        let mut seen = Vec::new();
        let deadline = Instant::now() + Duration::from_secs(5);
        while seen.is_empty() && Instant::now() < deadline {
            seen.extend(observer.poll());
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(
            matches!(&seen[..], [Update::Activity(a)] if a.kind == "outside" && a.value == "edit"),
            "{} updates",
            seen.len()
        );
        assert!(observer.active_tools.is_empty());
    }

    #[test]
    fn shell_reads_reach_the_observer_as_files_without_changing_state() {
        use base64::Engine;
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        let endpoint = observer
            .directory
            .path()
            .join("events.sock")
            .to_string_lossy()
            .into_owned();
        let id =
            |i: usize| base64::engine::general_purpose::STANDARD.encode(format!("src/f{i}.rs"));
        let shell = move |i: usize| HookEvent {
            session_id: "fixture".into(),
            event: "ShellRead".into(),
            tool: "Bash".into(),
            actor: String::new(),
            call_id: Some("call".into()),
            successful: true,
            file_id: Some(id(i)),
            background: 0,
            commands: 0,
            text: None,
        };
        // The command's own return, then a file per packet: more than the socket's
        // 4 KiB buffer holds, drained while the sender waits. The supervisor
        // drains every 10 ms; here every 2 ms, because the sender's 100 ms budget
        // drops a suffix on a slower host (GitHub's runner lost 5 of 65 at 10 ms),
        // a designed loss this test isn't about.
        let mut packets = vec![HookEvent {
            event: "PostToolUse".into(),
            file_id: None,
            ..shell(0)
        }];
        packets.extend((0..crate::shell_reads::FILE_LIMIT).map(shell));
        let sender = std::thread::spawn(move || send_packets(&endpoint, packets));
        let mut seen = Vec::new();
        let deadline = Instant::now() + Duration::from_secs(5);
        while seen.len() <= crate::shell_reads::FILE_LIMIT && Instant::now() < deadline {
            for update in observer.poll() {
                if let Update::Activity(a) = update {
                    seen.push((a.kind, a.file_id));
                }
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        sender.join().unwrap().unwrap();
        assert_eq!(seen.len(), crate::shell_reads::FILE_LIMIT + 1);
        assert_eq!(seen[0], ("tool_finished".to_string(), None));
        for (i, (kind, file)) in seen[1..].iter().enumerate() {
            assert!(kind == "read" && *file == Some(id(i)));
        }
        assert_eq!(observer.state, "working");
        assert!(observer.active_tools.is_empty());
        // A shell packet needs a file and a finished command.
        assert!(!valid_packet(&HookEvent {
            file_id: None,
            ..shell(0)
        }));
        assert!(!valid_packet(&HookEvent {
            successful: false,
            ..shell(0)
        }));
        assert_eq!(
            activity_for(&HookEvent {
                event: "ShellSearch".into(),
                ..shell(0)
            })
            .unwrap()
            .kind,
            "search"
        );
    }

    #[test]
    fn failed_root_turn_needs_attention_until_new_prompt_without_stopping_terminal() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(tool_event(
            "StopFailure",
            "oauth_org_not_allowed",
            None,
            "child",
        ));
        assert_eq!(observer.state, "working");
        let failure = tool_event("StopFailure", "oauth_org_not_allowed", None, "");
        assert!(valid_packet(&failure));
        let activity = activity_for(&failure).unwrap();
        assert_eq!(activity.kind, "turn_failed");
        assert_eq!(activity.value, "oauth_org_not_allowed");
        assert!(activity.file_id.is_none());
        observer.reduce(failure);
        assert_eq!(observer.state, "error");
        for event in ["PostToolUse", "idle_prompt", "Stop"] {
            observer.reduce(tool_event(event, "Read", Some("late"), ""));
            assert_eq!(observer.state, "error");
        }
        observer.reduce(tool_event("UserPromptSubmit", "", None, "child"));
        assert_eq!(observer.state, "error");
        for i in 0..TRACKING_LIMIT + 20 {
            observer.reduce(tool_event(
                "PermissionRequest",
                "Read",
                Some(&format!("late-{i}")),
                "",
            ));
            assert_eq!(observer.state, "error");
        }
        assert!(observer.pending.is_empty());
        assert!(!observer.tracking_gap);
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        assert_eq!(observer.state, "working");
        assert_eq!(failure_kind("SECRET ERROR TEXT"), "unknown");
        assert!(!valid_packet(&tool_event(
            "StopFailure",
            "arbitrary",
            None,
            ""
        )));
    }

    #[test]
    fn exact_file_identity_withholds_symlinks_missing_directories_and_traversal() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let workspace = root.join("work");
        std::fs::create_dir(&workspace).unwrap();
        std::fs::create_dir(workspace.join("src")).unwrap();
        std::fs::write(workspace.join("src/a.txt"), "fixture").unwrap();
        std::fs::write(root.join("outside"), "fixture").unwrap();
        symlink(root.join("outside"), workspace.join("link")).unwrap();
        symlink(workspace.join("src"), workspace.join("alias")).unwrap();
        assert_eq!(
            file_identity(&workspace, &workspace.join("src/a.txt")),
            Some("c3JjL2EudHh0".into())
        );
        for path in [
            root.join("outside"),
            workspace.join("link"),
            workspace.join("alias/a.txt"),
            workspace.join("src"),
            workspace.join("absent"),
            workspace.join("src/../src/a.txt"),
            workspace.join("src/./a.txt"),
            Path::new("src/a.txt").to_owned(),
        ] {
            assert_eq!(file_identity(&workspace, &path), None, "{}", path.display());
        }
        // APFS requires valid Unicode; Linux fixtures additionally exercise raw names.
        #[cfg(not(target_os = "macos"))]
        {
            use std::os::unix::ffi::OsStringExt;
            let raw = std::ffi::OsString::from_vec(vec![b'x', 0xff]);
            std::fs::write(workspace.join(&raw), "fixture").unwrap();
            assert_eq!(
                file_identity(&workspace, &workspace.join(&raw)),
                Some("eP8=".into())
            );
        }
    }

    #[test]
    fn observation_success_is_distinct_from_attempt_failure_and_directory_search() {
        let mut packet = tool_event("PreToolUse", "Read", Some("a"), "child");
        packet.file_id = Some("YS50eHQ=".into());
        let start = activity_for(&packet).unwrap();
        assert_eq!(start.kind, "tool_started");
        assert!(start.file_id.is_none());
        assert_eq!(start.actor_id.as_deref(), Some("child"));
        packet.event = "PostToolUse".into();
        assert_eq!(activity_for(&packet).unwrap().kind, "tool_failed");
        assert!(activity_for(&packet).unwrap().file_id.is_none());
        packet.successful = true;
        assert_eq!(activity_for(&packet).unwrap().file_id, packet.file_id);
        packet.event = "PostToolUseFailure".into();
        assert!(activity_for(&packet).unwrap().file_id.is_none());
        packet = tool_event("PostToolUse", "Grep", None, "");
        let search = activity_for(&packet).unwrap();
        assert_eq!(search.kind, "search");
        assert!(search.file_id.is_none());
    }

    #[test]
    fn packets_duplicate_by_actor_call_stage_and_have_bounded_tracking() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        let packet = tool_event("PreToolUse", "Read", Some("call"), "");
        assert!(!observer.duplicate(&packet));
        assert!(observer.duplicate(&packet));
        assert!(!observer.duplicate(&tool_event("PostToolUse", "Read", Some("call"), "")));
        assert!(!observer.duplicate(&tool_event("PreToolUse", "Read", Some("call"), "child")));
        for i in 0..TRACKING_LIMIT + 20 {
            let packet = tool_event("PreToolUse", "Read", Some(&format!("call-{i}")), "");
            observer.duplicate(&packet);
            observer.reduce(packet);
        }
        assert_eq!(observer.recent.len(), TRACKING_LIMIT);
        assert_eq!(observer.active_tools.len(), TRACKING_LIMIT);
        assert!(observer.tracking_gap);
        observer.reduce(tool_event("PermissionRequest", "Read", None, ""));
        for i in 0..TRACKING_LIMIT + 20 {
            observer.reduce(tool_event(
                "PostToolUse",
                "Read",
                Some(&format!("call-{i}")),
                "",
            ));
        }
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event("Stop", "", None, ""));
        assert_eq!(observer.state, "review");
        assert!(!observer.tracking_gap);
    }

    #[test]
    fn private_socket_rejects_foreign_oversized_and_malformed_packets_without_control_failure() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        let sender = UnixDatagram::unbound().unwrap();
        sender
            .connect(observer.directory.path().join("events.sock"))
            .unwrap();
        // Darwin rejects these at send; other platforms may deliver a truncated packet.
        let _ = sender.send(&vec![b'x'; PACKET_BYTES + 10]);
        let mut packet = tool_event("PostToolUse", "Read", Some("a"), "");
        packet.session_id = "foreign".into();
        sender.send(&serde_json::to_vec(&packet).unwrap()).unwrap();
        packet.session_id = "fixture".into();
        packet.file_id = Some("Li4vYQ==".into());
        sender.send(&serde_json::to_vec(&packet).unwrap()).unwrap();
        assert!(observer.poll().is_empty());
        packet.file_id = Some("YS50eHQ=".into());
        sender.send(&serde_json::to_vec(&packet).unwrap()).unwrap();
        sender.send(&serde_json::to_vec(&packet).unwrap()).unwrap();
        assert_eq!(
            observer
                .poll()
                .iter()
                .filter(|u| matches!(u, Update::Activity(_)))
                .count(),
            1
        );
    }

    #[test]
    fn pending_request_pressure_cannot_clear_or_downgrade_an_approval() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        for i in 0..TRACKING_LIMIT + 20 {
            observer.reduce(tool_event(
                "PermissionRequest",
                "Read",
                Some(&format!("call-{i}")),
                "",
            ));
        }
        assert_eq!(observer.pending.len(), TRACKING_LIMIT);
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event(
            "PreToolUse",
            "AskUserQuestion",
            Some("question"),
            "child",
        ));
        assert_eq!(observer.state, "approval");
        for i in 0..TRACKING_LIMIT {
            observer.reduce(tool_event(
                "PostToolUse",
                "Read",
                Some(&format!("call-{i}")),
                "",
            ));
        }
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        assert_eq!(observer.state, "working");
        assert!(observer.pending.is_empty() && !observer.tracking_gap);
    }
    fn event(name: &str, key: &str) -> HookEvent {
        HookEvent {
            session_id: "fixture".into(),
            event: name.into(),
            tool: "Bash".into(),
            actor: String::new(),
            call_id: Some(key.into()),
            file_id: None,
            successful: name == "PostToolUse",
            background: 0,
            commands: 0,
            text: None,
        }
    }
    #[test]
    fn concurrent_tools_do_not_clear_an_outstanding_permission() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(event("UserPromptSubmit", ""));
        observer.reduce(event("PermissionRequest", "a"));
        observer.reduce(event("PostToolUse", "b"));
        assert_eq!(observer.state, "approval");
        observer.reduce(event("PostToolUse", "a"));
        assert_eq!(observer.state, "working");
        observer.reduce(event("Stop", ""));
        assert_eq!(observer.state, "review");
        let mut child = event("Stop", "");
        child.actor = "child".into();
        observer.reduce(event("UserPromptSubmit", ""));
        observer.reduce(child);
        assert_eq!(observer.state, "working");
    }

    fn tool_event(name: &str, tool: &str, id: Option<&str>, actor: &str) -> HookEvent {
        HookEvent {
            session_id: "fixture".into(),
            event: name.into(),
            tool: tool.into(),
            actor: actor.into(),
            call_id: id.map(str::to_owned),
            file_id: None,
            successful: name == "PostToolUse",
            background: 0,
            commands: 0,
            text: None,
        }
    }

    fn root_stop(background: u16) -> HookEvent {
        HookEvent {
            background,
            ..tool_event("Stop", "", None, "")
        }
    }

    #[test]
    fn background_agents_are_counted_from_the_stop_payload() {
        // The shape installed Claude Code 2.1.301 sent (hook probe, October 16).
        let value = json!({"background_tasks": [
            {"id": "ad385d0b37f83a38a", "type": "subagent", "status": "running",
             "description": "Sleep then read a.txt", "agent_type": "general-purpose"},
            {"id": "b24r9oen3", "type": "shell", "status": "running", "command": "sleep 25"},
            {"id": "w1", "type": "workflow", "status": "pending"},
            {"id": "m1", "type": "monitor", "status": "running"},
            {"id": "t1", "type": "teammate", "status": "idle"},
            {"id": "done", "type": "subagent", "status": "completed"},
            {"id": "x", "type": "subagent", "status": "killed"}
        ]});
        assert_eq!(background_agents(&value), 2);
        assert_eq!(background_commands(&value), 2);
        assert_eq!(background_agents(&json!({"background_tasks": []})), 0);
        assert_eq!(background_agents(&json!({})), 0);
        assert_eq!(background_agents(&json!({"background_tasks": "x"})), 0);
        assert_eq!(background_commands(&json!({})), 0);
        let finished = json!({"background_tasks": [
            {"id": "s", "type": "shell", "status": "completed", "command": "sleep 1"},
            {"id": "f", "type": "shell", "status": "failed"},
            {"id": "u", "type": "shell"}
        ]});
        assert_eq!(background_commands(&finished), 0);
    }

    #[test]
    fn a_reply_that_leaves_commands_running_is_not_finished_until_claude_wakes() {
        let commands = |count: u16| HookEvent {
            commands: count,
            ..root_stop(0)
        };
        assert!(valid_packet(&commands(1)));
        let mut child = commands(1);
        child.actor = "child".into();
        assert!(!valid_packet(&child));
        assert!(!valid_packet(&HookEvent {
            commands: 1,
            ..tool_event("UserPromptSubmit", "", None, "")
        }));
        assert!(!serde_json::to_string(&root_stop(0))
            .unwrap()
            .contains("commands"));

        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(tool_event("PreToolUse", "Bash", Some("tests"), ""));
        observer.reduce(tool_event("PermissionRequest", "Bash", Some("other"), ""));
        // The reply ends while its test run goes on: no attention, and the root's
        // own requests are settled as by any Stop.
        observer.reduce(commands(1));
        assert_eq!(observer.state, "background");
        assert!(observer.pending.is_empty() && observer.active_tools.is_empty());
        // Claude wakes the main agent when the run ends; its reply finishes the turn.
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        assert_eq!(observer.state, "working");
        observer.reduce(commands(0));
        assert_eq!(observer.state, "review");
        // A background agent still means Working, commands or not; a child's
        // Stop never ends the main agent's turn.
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(HookEvent {
            commands: 2,
            ..root_stop(1)
        });
        assert_eq!(observer.state, "working");
        observer.reduce(tool_event("Stop", "", None, "bg"));
        assert_eq!(observer.state, "working");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(commands(2));
        assert_eq!(observer.state, "background");
        // One of them ends and Claude wakes the agent: the other still holds.
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(commands(1));
        assert_eq!(observer.state, "background");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(commands(0));
        assert_eq!(observer.state, "review");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(commands(2));
        assert_eq!(observer.state, "background");
        // A dev server left running holds only the reply that started it: once the
        // next turn starts, later replies finish as usual while it runs. A new
        // command holds again; one that ended makes room for the next.
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(commands(2));
        assert_eq!(observer.state, "review");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(commands(3));
        assert_eq!(observer.state, "background");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(commands(1));
        assert_eq!(observer.state, "review");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(commands(2));
        assert_eq!(observer.state, "background");
        // A failed turn still wins.
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(HookEvent {
            tool: "server_error".into(),
            ..tool_event("StopFailure", "", None, "")
        });
        observer.reduce(commands(1));
        assert_eq!(observer.state, "error");
    }

    #[test]
    fn background_count_is_only_valid_on_a_root_stop_and_optional_on_the_wire() {
        assert!(valid_packet(&root_stop(1)));
        let mut child = root_stop(1);
        child.actor = "child".into();
        assert!(!valid_packet(&child));
        assert!(!valid_packet(&HookEvent {
            background: 1,
            ..tool_event("UserPromptSubmit", "", None, "")
        }));
        // Packets without background work keep their earlier form.
        let plain = serde_json::to_string(&root_stop(0)).unwrap();
        assert!(!plain.contains("background"));
        let parsed: HookEvent = serde_json::from_str(&plain).unwrap();
        assert_eq!(parsed.background, 0);
        let busy: HookEvent =
            serde_json::from_str(&serde_json::to_string(&root_stop(3)).unwrap()).unwrap();
        assert_eq!(busy.background, 3);
    }

    #[test]
    fn a_turn_that_ends_with_background_agents_keeps_working_until_they_finish() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(tool_event("PreToolUse", "Agent", Some("spawn"), ""));
        observer.reduce(tool_event("PostToolUse", "Agent", Some("spawn"), ""));
        // The main agent replies "launched" while its subagent runs.
        observer.reduce(root_stop(1));
        assert_eq!(observer.state, "working");
        observer.reduce(tool_event("PreToolUse", "Read", Some("r"), "bg"));
        observer.reduce(tool_event("PostToolUse", "Read", Some("r"), "bg"));
        observer.reduce(tool_event("Stop", "", None, "bg"));
        assert_eq!(observer.state, "working");
        // Claude wakes the main agent when the subagent finishes; its reply ends
        // with nothing left in the background.
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        assert_eq!(observer.state, "working");
        observer.reduce(root_stop(0));
        assert_eq!(observer.state, "review");
        // Two agents: the first one's wake still reports the second.
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(root_stop(2));
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(root_stop(1));
        assert_eq!(observer.state, "working");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(root_stop(0));
        assert_eq!(observer.state, "review");
    }

    #[test]
    fn a_background_agents_request_survives_the_root_stop_and_the_wake_prompt() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(tool_event("PreToolUse", "Bash", Some("root-call"), ""));
        observer.reduce(tool_event("PreToolUse", "Bash", Some("b1"), "bg1"));
        observer.reduce(tool_event("PermissionRequest", "Bash", Some("b1"), "bg1"));
        observer.reduce(root_stop(2));
        assert_eq!(observer.state, "approval");
        // The root's own unfinished call is settled by its Stop.
        assert!(!observer
            .active_tools
            .keys()
            .any(|(actor, _)| actor.is_empty()));
        // The other agent finishes and Claude wakes the main agent.
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event("PostToolUse", "Bash", Some("b1"), "bg1"));
        assert_eq!(observer.state, "working");
        observer.reduce(root_stop(1));
        assert_eq!(observer.state, "working");
        // A child question while backgrounded asks for input.
        observer.reduce(tool_event(
            "PreToolUse",
            "AskUserQuestion",
            Some("q"),
            "bg1",
        ));
        assert_eq!(observer.state, "input");
        observer.reduce(tool_event(
            "PostToolUse",
            "AskUserQuestion",
            Some("q"),
            "bg1",
        ));
        assert_eq!(observer.state, "working");
    }

    #[test]
    fn without_background_agents_a_prompt_still_clears_every_request() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(tool_event("PreToolUse", "Bash", Some("c"), "child"));
        observer.reduce(tool_event("PermissionRequest", "Bash", Some("c"), "child"));
        assert_eq!(observer.state, "approval");
        // Interrupted with no Stop, then a new prompt: nothing is left waiting.
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        assert_eq!(observer.state, "working");
        // A turn that ended with background work, then a plain end: cleared again.
        observer.reduce(root_stop(1));
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(root_stop(0));
        observer.reduce(tool_event("PreToolUse", "Bash", Some("d"), "child"));
        observer.reduce(tool_event("PermissionRequest", "Bash", Some("d"), "child"));
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        assert_eq!(observer.state, "working");
        // A failed turn still wins over background work.
        observer.reduce(root_stop(1));
        observer.reduce(HookEvent {
            tool: "server_error".into(),
            ..tool_event("StopFailure", "", None, "")
        });
        assert_eq!(observer.state, "error");
    }

    #[test]
    fn denied_read_batch_completion_unmasks_the_next_question() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(tool_event("PreToolUse", "Read", Some("denied"), ""));
        observer.reduce(tool_event("PermissionRequest", "Read", None, ""));
        observer.reduce(tool_event("permission_prompt", "", None, ""));
        assert_eq!(observer.state, "approval");
        // Manual denial has no PostToolUse/Failure. The documented batch
        // boundary supplies completion identity, not evidence of a file read.
        observer.reduce(tool_event("PostToolBatch", "Read", Some("denied"), ""));
        observer.reduce(tool_event(
            "PreToolUse",
            "AskUserQuestion",
            Some("question"),
            "",
        ));
        observer.reduce(tool_event("PermissionRequest", "AskUserQuestion", None, ""));
        observer.reduce(tool_event("permission_prompt", "", None, ""));
        assert_eq!(observer.state, "input");
        observer.reduce(tool_event(
            "PostToolUse",
            "AskUserQuestion",
            Some("question"),
            "",
        ));
        assert_eq!(observer.state, "working");
        observer.reduce(tool_event("Stop", "", None, ""));
        assert_eq!(observer.state, "review");
    }

    #[test]
    fn batch_completion_preserves_concurrent_actor_tool_and_candidate_attention() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        for (id, actor) in [("one", ""), ("two", ""), ("one", "child")] {
            observer.reduce(tool_event("PreToolUse", "Read", Some(id), actor));
            observer.reduce(tool_event("PermissionRequest", "Read", None, actor));
        }
        for (tool, id, actor) in [
            ("Edit", "one", ""),
            ("Read", "unknown", ""),
            ("Read", "one", "foreign"),
        ] {
            observer.reduce(tool_event("PostToolBatch", tool, Some(id), actor));
            assert_eq!(observer.active_tools.len(), 3);
            assert_eq!(observer.state, "approval");
        }
        for id in ["one", "one", "two"] {
            observer.reduce(tool_event("PostToolBatch", "Read", Some(id), ""));
            assert_eq!(observer.state, "approval");
        }
        observer.reduce(tool_event(
            "PreToolUse",
            "AskUserQuestion",
            Some("question"),
            "",
        ));
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event("PostToolBatch", "Read", Some("one"), "child"));
        assert_eq!(observer.state, "input");
        observer.reduce(tool_event(
            "PostToolBatch",
            "AskUserQuestion",
            Some("question"),
            "",
        ));
        assert_eq!(observer.state, "working");
        observer.reduce(tool_event("Stop", "", None, ""));
        observer.reduce(tool_event("PostToolBatch", "Read", Some("one"), ""));
        assert_eq!(observer.state, "review");
    }

    #[test]
    fn batch_completion_does_not_guess_uncorrelated_or_overflowed_attention() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("PermissionRequest", "Read", None, ""));
        observer.reduce(tool_event("PreToolUse", "Read", Some("later"), ""));
        observer.reduce(tool_event("PostToolBatch", "Read", Some("later"), ""));
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        observer.reduce(tool_event("permission_prompt", "", None, ""));
        observer.reduce(tool_event("PreToolUse", "Read", Some("later"), ""));
        observer.reduce(tool_event("PostToolBatch", "Read", Some("later"), ""));
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
        for i in 0..TRACKING_LIMIT + 1 {
            observer.reduce(tool_event(
                "PreToolUse",
                "Read",
                Some(&format!("call-{i}")),
                "",
            ));
        }
        observer.reduce(tool_event("PermissionRequest", "Read", None, ""));
        for i in 0..TRACKING_LIMIT + 1 {
            observer.reduce(tool_event(
                "PostToolBatch",
                "Read",
                Some(&format!("call-{i}")),
                "",
            ));
        }
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event("StopFailure", "unknown", None, ""));
        observer.reduce(tool_event("PostToolBatch", "Read", Some("call-0"), ""));
        assert_eq!(observer.state, "error");
    }

    #[test]
    fn batch_metadata_is_bounded_and_never_claims_file_success() {
        let value = json!({"tool_calls":[
            {"tool_name":"Read","tool_use_id":"denied","tool_input":{"file_path":"/SECRET"},"tool_response":"SECRET denied"},
            {"tool_name":"Read","tool_use_id":null},
            {"tool_name":"Read","tool_use_id":123},
            {"tool_name":"SECRET tool","tool_use_id":"bad"},
            {"tool_name":"Edit","tool_use_id":"edited","tool_response":[{"text":"SECRET"}]}
        ]});
        let packets = batch_packets(&value, "fixture", "child");
        assert_eq!(packets.len(), 2);
        for packet in &packets {
            assert!(valid_packet(packet));
            assert!(activity_for(packet).is_none());
            assert_eq!(packet.actor, "child");
            assert!(!serde_json::to_string(packet).unwrap().contains("SECRET"));
        }
        assert!(batch_packets(&value, "fixture", "bad actor").is_empty());
        assert!(batch_packets(&json!({"tool_calls":{}}), "fixture", "").is_empty());
        let large = json!({"tool_calls":vec![json!({"tool_name":"Read","tool_use_id":"call"});TRACKING_LIMIT + 1]});
        assert_eq!(batch_packets(&large, "fixture", "").len(), TRACKING_LIMIT);
        assert!(!valid_packet(&tool_event(
            "PostToolBatch",
            "Read",
            None,
            ""
        )));
        let mut forged = tool_event("PostToolBatch", "Read", Some("call"), "");
        forged.successful = true;
        assert!(!valid_packet(&forged));
    }

    #[test]
    fn batch_registration_starts_at_the_inspected_cli_contract() {
        use std::os::unix::fs::PermissionsExt;
        let directory = tempfile::tempdir().unwrap();
        let program = directory.path().join("claude-fixture");
        for (output, supported) in [
            ("2.1.289 (Claude Code)", true),
            ("2.1.288 (Claude Code)", false),
            ("2.1.290 (Claude Code)", true),
            ("2.1.299 (Claude Code)", true),
            ("2.2.0 (Claude Code)", true),
            ("3.0.0 (Claude Code)", true),
            ("2.0.999 (Claude Code)", false),
            ("2.1 (Claude Code)", false),
            ("2.1.299", false),
            ("2.1.299-beta (Claude Code)", false),
            ("unknown", false),
        ] {
            std::fs::write(
                &program,
                format!("#!/bin/sh\n[ \"$1\" = --version ] || exit 9\nprintf '%s\\n' '{output}'\n"),
            )
            .unwrap();
            std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o700)).unwrap();
            assert_eq!(batch_supported(&program), supported);
            let observer =
                ClaudeObserver::new("fixture", Path::new("/fixture"), supported).unwrap();
            let config: Value = serde_json::from_slice(
                &std::fs::read(observer.directory.path().join("hooks/hooks.json")).unwrap(),
            )
            .unwrap();
            assert_eq!(config["hooks"].get("PostToolBatch").is_some(), supported);
            assert!(config["hooks"]["PostToolBatch"][0].get("matcher").is_none());
            assert!(config["hooks"].get("PermissionRequest").is_some());
        }
        assert!(!batch_supported(&directory.path().join("absent")));
    }

    #[test]
    fn question_is_input_even_when_a_permission_notification_arrives() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event(
            "PreToolUse",
            "AskUserQuestion",
            Some("question"),
            "",
        ));
        observer.reduce(tool_event("permission_prompt", "", None, ""));
        assert_eq!(observer.state, "input");
        observer.reduce(tool_event(
            "PostToolUse",
            "AskUserQuestion",
            Some("question"),
            "",
        ));
        assert_eq!(observer.state, "working");
    }

    #[test]
    fn question_permission_without_call_id_clears_after_answer() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event(
            "PreToolUse",
            "AskUserQuestion",
            Some("question"),
            "",
        ));
        observer.reduce(tool_event("PermissionRequest", "AskUserQuestion", None, ""));
        assert_eq!(observer.state, "input");
        observer.reduce(tool_event(
            "PostToolUse",
            "AskUserQuestion",
            Some("question"),
            "",
        ));
        assert_eq!(observer.state, "working");
    }

    #[test]
    fn permission_without_call_id_tracks_candidates_and_actor() {
        let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
        observer.reduce(tool_event("PreToolUse", "Bash", Some("one"), ""));
        observer.reduce(tool_event("PreToolUse", "Bash", Some("two"), ""));
        observer.reduce(tool_event("PermissionRequest", "Bash", None, ""));
        observer.reduce(tool_event("PostToolUse", "Read", Some("unrelated"), ""));
        observer.reduce(tool_event("PostToolUse", "Bash", Some("one"), "child"));
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event("PostToolUse", "Bash", Some("two"), ""));
        assert_eq!(observer.state, "approval");
        observer.reduce(tool_event("PostToolUseFailure", "Bash", Some("one"), ""));
        assert_eq!(observer.state, "working");
    }
}
