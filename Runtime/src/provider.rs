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
    /// N11: Claude Code's task moved to this conversation (`/clear`,
    /// `/resume`): Resume continues it.
    Conversation(String),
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
    /// N11: on a root SessionStart that moved the task to another conversation
    /// (`/clear`, `/resume`; its source is the packet's `tool`), that
    /// conversation's id, so Resume continues it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    conversation: Option<String>,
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
    /// N11: the conversation the task moved to (`/clear`, `/resume`); None
    /// while it is the one launched with the task's own id.
    conversation: Option<String>,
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
            conversation: None,
        })
    }
    /// N11: Resume continues `id`, the conversation the task last moved to,
    /// and the hooks follow it from the start.
    pub fn continue_conversation(&mut self, id: &str) -> Result<()> {
        if !safe_id(id, 128) {
            bail!("invalid conversation id");
        }
        crate::conversation::set_conversation(self.directory.path(), id)?;
        self.conversation = Some(id.to_owned());
        Ok(())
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
        args.extend([
            "--resume".into(),
            self.conversation.clone().unwrap_or_else(|| self.id.clone()),
        ]);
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
                        if let Some(id) = &event.conversation {
                            self.conversation = Some(id.clone());
                            updates.push(Update::Conversation(id.clone()));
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
        if event.conversation.is_some() {
            // N11: a new conversation (`/clear`, `/resume`) in the same
            // terminal: nothing of the last one is pending any more, and
            // Claude waits at its prompt.
            self.pending.clear();
            self.active_tools.clear();
            self.recent.clear();
            self.untracked_attention = None;
            self.tracking_gap = false;
            self.failed_turn = false;
            self.background = false;
            self.commands = 0;
            self.settled_commands = 0;
            self.unsettled = None;
            self.state = "ready".into();
            return;
        }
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
            && event.conversation.is_none()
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
            && event.conversation.is_none()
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
        // N11: a conversation only on a root SessionStart that names its source.
        && (if event.event == "SessionStart" {
            match &event.conversation {
                Some(id) => {
                    safe_id(id, 128)
                        && event.actor.is_empty()
                        && event.call_id.is_none()
                        && crate::conversation::conversation_source(Some(&event.tool)).is_some()
                }
                None => event.tool.is_empty(),
            }
        } else {
            event.conversation.is_none()
        })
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
        "SessionStart" if event.conversation.is_some() => crate::conversation::KIND,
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
    let event = value["hook_event_name"]
        .as_str()
        .context("missing hook event")?;
    let folder = Path::new(&args[2])
        .parent()
        .context("invalid hook endpoint")?;
    let Some(moved) = crate::conversation::follow(folder, &args[3], &value, event)? else {
        return Ok(());
    };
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
    } else if let Some((source, _)) = &moved {
        *source
    } else if event == "SessionStart" {
        ""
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
        conversation: moved.map(|(_, id)| id),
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
            conversation: None,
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
                    conversation: None,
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
            conversation: None,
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
                conversation: None,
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
mod tests;
