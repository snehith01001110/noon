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
    /// XP4: on an `outside` record with a file, the project and checkout holding it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub place: Option<crate::place::PlaceRef>,
    /// XP8: the task's copy whose workspace holds the file (its session id).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub copy: Option<String>,
}
pub enum Update {
    State(String),
    Activity(ClaudeActivity),
    /// N11: Claude Code's task moved to this conversation (`/clear`,
    /// `/resume`): Resume continues it.
    Conversation(String),
    /// The model or effort the agent reported (`agent_choice`), as a kind of
    /// `agent_choice::KINDS` and its value; the supervisor reports a change.
    Choice {
        kind: String,
        value: String,
    },
    /// MG10: another session's message reached the agent, from this process.
    Message(u32),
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
    /// XP4: on an `Outside` packet naming a file, the imported project and the
    /// checkout holding it (`file_id` is then relative to that checkout).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    place: Option<crate::place::PlaceRef>,
    /// XP8: a read, search or edit of a file in one of the task's copies (its
    /// session id; `file_id` is then relative to that copy's workspace).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    copy: Option<String>,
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
    /// PN3: which came first, and how many of its kind are asked (`waiting`).
    order: u64,
    asked: u16,
}
pub struct ClaudeObserver {
    directory: crate::private_tmp::Folder,
    /// AC4: Noon's MCP server, declared to Claude Code (`--mcp-config`).
    mcp_config: Option<std::path::PathBuf>,
    /// AT2: Read rules for the task's attachments.
    allowed: Vec<String>,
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
    /// N11: the conversation the task moved to (`/clear`, `/resume`).
    conversation: crate::conversation::Followed,
    /// XP8: the task's copies, given to the agent as working folders.
    add_dirs: Vec<std::path::PathBuf>,
    answers: waiting::Answers,
}
impl ClaudeObserver {
    pub fn new(id: &str, workspace: &Path, newer: waiting::NewerHooks) -> Result<Self> {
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
        let newer = [
            ("PostToolBatch", newer.batches),
            ("Interrupt", newer.interrupts),
        ];
        for (event, _) in newer.iter().filter(|(_, known)| *known) {
            hooks.insert(
                (*event).into(),
                json!([{"hooks":[{"type":"command","command":command,"timeout":2}]}]),
            );
        }
        std::fs::create_dir(directory.path().join(".claude-plugin"))?;
        std::fs::create_dir(directory.path().join("hooks"))?;
        std::fs::write(
            directory.path().join(".claude-plugin/plugin.json"),
            serde_json::to_vec(
                &json!({"name":"noon","version":"0.1.0","description":"Noon's view of this task (local)"}),
            )?,
        )?;
        std::fs::write(
            directory.path().join("hooks/hooks.json"),
            serde_json::to_vec(&json!({"hooks":hooks}))?,
        )?;
        Ok(Self {
            add_dirs: Vec::new(),
            directory,
            mcp_config: None,
            allowed: Vec::new(),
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
            conversation: Default::default(),
            answers: Default::default(),
        })
    }
    /// N11: Resume continues `id`, the conversation the task last moved to,
    /// and the hooks follow it from the start.
    pub fn continue_conversation(&mut self, id: &str) -> Result<()> {
        if !crate::conversation::valid_id(id) {
            bail!("invalid conversation id");
        }
        crate::conversation::set_conversation(self.directory.path(), id)?;
        self.conversation.current = Some(id.to_owned());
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
    /// AT2: what the task may do without asking beside Noon's tools: read its
    /// attachments. Claude Code doesn't restore it, so a resume passes it again.
    pub fn allow(&mut self, rules: Vec<String>) {
        self.allowed = rules;
    }
    /// `--mcp-config <file>` once declared, and one `--allowedTools` for Noon's
    /// tools and `allowed`: it takes several values, so another option follows it.
    fn declared(&self) -> Vec<String> {
        let mut args = Vec::new();
        let mut allowed = self.allowed.clone();
        if let Some(path) = &self.mcp_config {
            args.extend(["--mcp-config".into(), path.to_string_lossy().into_owned()]);
            allowed.insert(0, crate::agents::mcp::ALLOWED.into());
        }
        if !allowed.is_empty() {
            args.push("--allowedTools".into());
            args.extend(allowed);
        }
        args
    }
    /// XP8: the task's copies as working folders.
    pub fn add_dirs(&mut self, folders: Vec<std::path::PathBuf>) {
        self.add_dirs = folders;
    }
    /// `--add-dir W1 W2 …`: the option takes several folders, so another option
    /// (`--`, `--resume`) always follows it.
    fn added(&self) -> Vec<String> {
        if self.add_dirs.is_empty() {
            return Vec::new();
        }
        std::iter::once("--add-dir".into())
            .chain(
                self.add_dirs
                    .iter()
                    .map(|f| f.to_string_lossy().into_owned()),
            )
            .collect()
    }
    pub fn args(&self, prompt: &str) -> Vec<String> {
        let mut args = vec![
            "--plugin-dir".into(),
            self.directory.path().to_string_lossy().into_owned(),
            "--session-id".into(),
            self.id.clone(),
        ];
        args.extend(self.declared());
        args.extend(self.added());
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
        args.extend(self.added());
        args.extend([
            "--resume".into(),
            self.conversation
                .current
                .clone()
                .unwrap_or_else(|| self.id.clone()),
        ]);
        args
    }
    pub fn poll(&mut self) -> Vec<Update> {
        let mut updates: Vec<_> = self.answers.state().map(Update::State).collect();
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
                            || event.event == "Choice"
                            || event.event == "advice"
                            || event.event == "asked"
                            || event.event == "Message"
                            || event.event == "Outside";
                        if event.session_id != self.id
                            || !valid_packet(&event)
                            // Told twice: by its own hook, late, and by the next one.
                            || (event.conversation.is_some()
                                && event.conversation == self.conversation.current)
                            || (!record_only && self.duplicate(&event))
                        {
                            continue;
                        }
                        if let Some(activity) = activity_for(&event) {
                            updates.push(Update::Activity(activity));
                        }
                        if event.event == "Message" {
                            let from = event.text.as_deref().and_then(|t| t.parse().ok());
                            updates.extend(from.map(Update::Message));
                            continue;
                        }
                        // N11: the conversation the task moved to, kept for Resume
                        // once Claude Code has it (`conversation::Followed`).
                        let keep = match &event.conversation {
                            Some(id) => self.conversation.moved(id, &event.tool),
                            None if event.event == "UserPromptSubmit" && event.actor.is_empty() => {
                                self.conversation.prompted()
                            }
                            None => None,
                        };
                        updates.extend(keep.map(Update::Conversation));
                        if event.event == "Choice" {
                            updates.extend(event.text.clone().map(|value| Update::Choice {
                                kind: event.tool.clone(),
                                value,
                            }));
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
                                place: None,
                                copy: None,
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
            // Claude waits at its prompt. Commands of the last one that outlive it
            // (a dev server) hold no reply of this one.
            self.pending.clear();
            self.active_tools.clear();
            self.recent.clear();
            self.untracked_attention = None;
            self.tracking_gap = false;
            self.failed_turn = false;
            self.background = false;
            self.settled_commands = self.commands;
            self.unsettled = None;
            self.answers = Default::default();
            self.state = "ready".into();
            return;
        }
        if self.failed_turn && !(root && event.event == "UserPromptSubmit") {
            // Keep late callbacks out of the pending/overflow paths too: those
            // can return before the final state reduction below.
            return;
        }
        let notification = RequestKey::Notification(event.actor.clone());
        let approvals = self.before_hook(&event);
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
                let new = self.answers.request(state);
                let pending = self.pending.entry(key).or_insert(new);
                pending.asked = pending.asked.saturating_add(1);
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
                    self.pending.insert(key, self.answers.request("input"));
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
                // A generic delayed notification cannot reclassify an identified question,
                // nor ask again what was just answered, nor (it names no agent) what a
                // background agent asks already.
                if self.pending.is_empty() && !self.answers.just_now() {
                    if self.pending.len() >= TRACKING_LIMIT {
                        self.overflow_attention("approval");
                    } else {
                        self.pending
                            .insert(notification, self.answers.request("approval"));
                    }
                }
            }
            "elicitation_dialog" | "elicitation_url_dialog" => {
                if self.pending.len() >= TRACKING_LIMIT {
                    self.overflow_attention("input");
                    return;
                }
                self.pending
                    .insert(notification, self.answers.request("input"));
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
            // The user ended the turn: Esc, or No to an approval. No Stop follows.
            "Interrupt" if root => self.interrupted(),
            // A Claude Code without that hook: idle after an answer, the answer was No.
            "idle_prompt" if root && self.pending.is_empty() && self.answers.unconfirmed() => {
                self.left()
            }
            _ => {}
        }
        self.after_hook(&event, approvals);
        self.keep_waiting();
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
}

/// AC2: an advice packet's text is at most this many characters.
pub const ADVICE_CHARS: usize = 600;

fn valid_packet(event: &HookEvent) -> bool {
    if event.event == "Choice" {
        // The agent's model or effort (`agent_choice`), from a root event.
        return event
            .text
            .as_deref()
            .is_some_and(|text| crate::agent_choice::valid_text(&event.tool, text))
            && event.actor.is_empty()
            && event.call_id.is_none()
            && event.file_id.is_none()
            && !event.successful
            && event.background == 0
            && event.commands == 0
            && event.conversation.is_none()
            && event.place.is_none()
            && event.copy.is_none();
    }
    if event.event == "Message" {
        // MG10: the process that sent it, and nothing else of it.
        let from = event.text.as_deref().map(str::parse::<u32>);
        return matches!(from, Some(Ok(_)))
            && event.tool.is_empty()
            && event.actor.is_empty()
            && event.call_id.is_none()
            && event.file_id.is_none()
            && !event.successful
            && event.background == 0
            && event.commands == 0
            && event.conversation.is_none()
            && event.place.is_none()
            && event.copy.is_none();
    }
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
                | "Interrupt"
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
        // XP4: an `Outside` packet has a file exactly when it has a place, and a
        // place appears on no other packet.
        && (if event.event == "Outside" {
            crate::outside::valid(&event.tool)
                && event.successful
                && event.file_id.is_some() == event.place.is_some()
                && event.place.as_ref().is_none_or(crate::place::PlaceRef::valid)
        } else {
            event.place.is_none()
        })
        // XP8: a copy only on a file the task's tools or shell read, searched or edited.
        && event.copy.as_ref().is_none_or(|copy| {
            safe_id(copy, 128)
                && event.file_id.is_some()
                && matches!(event.event.as_str(), "PostToolUse" | "ShellRead" | "ShellSearch")
        })
        && (event.actor.is_empty() || safe_id(&event.actor, 256))
        // N11: a conversation only on a root SessionStart that names its source.
        && (if event.event == "SessionStart" {
            match &event.conversation {
                Some(id) => {
                    crate::conversation::valid_id(id)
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
        file_id: if matches!(
            kind,
            "read" | "search" | "edit" | "advice" | "asked" | crate::outside::KIND
        ) {
            event.file_id.clone()
        } else {
            None
        },
        actor_id: (!event.actor.is_empty()).then(|| event.actor.clone()),
        call_id: event.call_id.clone(),
        text: event.text.clone(),
        place: event.place.clone(),
        copy: event.copy.clone(),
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

mod hook;
pub(crate) mod waiting;
pub use hook::forward_hook;
pub(crate) use hook::send_by;
#[cfg(test)]
use hook::{background_agents, background_commands, batch_packets, send_packets};

#[cfg(test)]
mod outside_tests;
#[cfg(test)]
mod tests;
