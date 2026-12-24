//! The Codex hook command (`atlas-runtime codex-event`): reads one hook
//! payload, sends its packets to the task's socket and prints what Noon tells
//! the agent (moved out of `codex.rs` whole, XP4).
use super::*;
use crate::hook_limit::{Answer, Progress};
use std::io::Read;

/// The hook's work, run by `hook_limit::run`: its events are sent here, what it
/// tells the agent is returned.
pub fn forward_hook(progress: &mut Progress) -> Result<Option<Answer>> {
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
        return Ok(None);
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
        return Ok(None);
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
        return Ok(None);
    }
    let projects = crate::place::Lazy::with_copies(crate::place::copies_from_env());
    let (reads, elsewhere) = hook.packets(&workspace, &projects);
    for packet in reads.iter().chain(&elsewhere) {
        if !send(packet)? {
            break;
        }
    }
    progress.events_sent();
    // AC2: the brief, delta or notes, after the hook's own packets.
    let p = &hook.packet;
    if p.unreadable || !p.actor.is_empty() {
        return Ok(None);
    }
    // `agent_choice`: the model the payload names, and the effort Codex's settings
    // keep at a session's start and a turn's end (no payload names it).
    let saved = matches!(p.event.as_str(), "SessionStart" | "Stop")
        .then(crate::agent_choice::codex_saved_effort)
        .flatten();
    for (kind, value) in [("model", hook.model.clone()), ("saved_effort", saved)] {
        if let Some(value) = value {
            let _ = send(&Packet::choice(&owner, &p.thread, kind, value));
        }
    }
    // A read in one of the task's copies isn't a path of its own project (XP10).
    let own: Vec<&Packet> = reads.iter().filter(|r| r.copy.is_none()).collect();
    let moment = if !own.is_empty() {
        Some(crate::agents::hooks::Moment::Read(
            own.iter()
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
            .and_then(|value| {
                crate::agents::hooks::codex_moment(&value, Path::new(&workspace)).or_else(|| {
                    // XP10: a patch (or, XP11, a shell write) about to edit one of the task's copies.
                    let cwd = value["cwd"].as_str().map(Path::new);
                    let paths = crate::agents::hooks::patch_paths(&value["tool_input"]);
                    let paths: Vec<&str> = paths.iter().map(String::as_str).collect();
                    crate::agents::hooks::in_copies(&projects.1, cwd, &paths).or_else(|| {
                        let input = &value["tool_input"];
                        crate::agents::hooks::shell_copy_moment(input, cwd, &projects.1).or_else(
                            || {
                                // MG6: otherwise the files its text names.
                                let workspace = Path::new(&workspace);
                                crate::agents::hooks::shell_command(&value, workspace)
                            },
                        )
                    })
                })
            })
    } else {
        None
    };
    use crate::agents::hooks::Moment;
    // XP10: otherwise a copy's files read, otherwise an edit of a project's own folder.
    let moment = moment
        .or_else(|| {
            let copy = reads.iter().find_map(|r| r.copy.clone())?;
            let paths = reads
                .iter()
                .filter(|r| r.copy.as_ref() == Some(&copy))
                .filter_map(|r| crate::agents::facts::decode_path(r.file.as_deref()?))
                .collect();
            let copy = projects.1.iter().find(|c| c.session_id == copy)?.clone();
            Some(Moment::InCopy { copy, paths })
        })
        .or_else(|| {
            let (project, path) = elsewhere.iter().find_map(|e| {
                let place = e
                    .place
                    .as_ref()
                    .filter(|p| p.checkout == crate::place::Checkout::Folder)?;
                (e.tool == "edit")
                    .then(|| {
                        Some((
                            place.project.clone(),
                            crate::agents::facts::decode_path(e.file.as_deref()?)?,
                        ))
                    })
                    .flatten()
            })?;
            let name = projects
                .get()
                .and_then(|p| p.name(&project))
                .unwrap_or("another project")
                .to_owned();
            Some(Moment::OriginalEdit {
                project,
                name,
                path,
                workspace: workspace.to_string(),
            })
        })
        .or_else(|| crate::agents::hooks::finished_tool(&p.event));
    let (Some(moment), Some(folder)) = (moment, Path::new(&endpoint).parent()) else {
        return Ok(None);
    };
    let Some(context) = crate::agents::hooks::Context::from_env(&owner, folder) else {
        return Ok(None);
    };
    let Some(reply) = crate::agents::hooks::reply(&p.event, moment, &context) else {
        return Ok(None);
    };
    let packets = reply
        .advice
        .iter()
        .map(|advice| Packet {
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
            moved: None,
            place: None,
            copy: None,
        })
        .filter_map(|packet| serde_json::to_string(&packet).ok())
        .filter(|packet| packet.len() <= PACKET_BYTES)
        .collect();
    Ok(Some(Answer::new(&context, reply, &endpoint, packets)))
}

/// A readable hook payload: its packet and, for a finished shell command, the
/// command and the directory Codex reported.
pub(super) struct Hook {
    pub(super) packet: Packet,
    pub(super) command: Option<String>,
    pub(super) cwd: Option<String>,
    /// `agent_choice`: the model the payload names.
    pub(super) model: Option<String>,
}
impl Hook {
    /// One packet per workspace file the command read or searched. Relative paths
    /// resolve against the payload's `cwd` (the command's `workdir` since Codex
    /// 0.166; XP0 measured 0.167–0.169), following a leading `cd`.
    #[cfg(test)]
    pub(super) fn reads(&self, workspace: &str) -> Vec<Packet> {
        self.packets(workspace, &crate::place::Lazy::none()).0
    }

    /// The workspace's reads and searches, then (XP4) `Outside` packets for the
    /// files of imported projects outside the workspace the command read,
    /// searched or plainly wrote, or the patch named. The projects are read only
    /// for a path outside the workspace.
    pub(super) fn packets(
        &self,
        workspace: &str,
        projects: &crate::place::Lazy,
    ) -> (Vec<Packet>, Vec<Packet>) {
        let p = &self.packet;
        let Some(command) = self.command.as_deref() else {
            return (Vec::new(), Vec::new());
        };
        if p.unreadable || p.event != "PostToolUse" || p.failed || p.call.is_none() {
            return (Vec::new(), Vec::new());
        }
        let cwd = self.cwd.as_deref().map(Path::new);
        let workspace = Path::new(workspace);
        let packet =
            |event: &str, tool: &str, file: String, place: Option<crate::place::PlaceRef>| Packet {
                owner: p.owner.clone(),
                thread: p.thread.clone(),
                event: event.into(),
                tool: tool.into(),
                actor: p.actor.clone(),
                call: p.call.clone(),
                turn: p.turn.clone(),
                root_start: false,
                failed: false,
                unreadable: false,
                file: Some(file),
                text: None,
                moved: None,
                place,
                copy: None,
            };
        let kind = |access| match access {
            crate::shell_reads::Access::Read => "read",
            crate::shell_reads::Access::Search => "search",
        };
        let (mut reads, mut elsewhere) = (Vec::new(), Vec::new());
        match p.tool.as_str() {
            "Bash" => {
                let (inside, places) = crate::place::shell_reads(projects, command, cwd, workspace);
                for (access, file, copy) in inside {
                    let event = match access {
                        crate::shell_reads::Access::Read => "ShellRead",
                        crate::shell_reads::Access::Search => "ShellSearch",
                    };
                    let mut read = packet(event, &p.tool, file, None);
                    read.copy = copy;
                    reads.push(read);
                }
                for (access, place) in places {
                    elsewhere.push(packet(
                        "Outside",
                        kind(access),
                        place.file_id,
                        Some(place.at),
                    ));
                }
                for place in crate::place::shell_writes(projects, command, cwd, workspace) {
                    elsewhere.push(packet("Outside", "edit", place.file_id, Some(place.at)));
                }
            }
            "apply_patch" => {
                for place in crate::place::patched(projects, command, cwd, workspace) {
                    elsewhere.push(packet("Outside", "edit", place.file_id, Some(place.at)));
                }
            }
            _ => {}
        }
        reads.retain(Packet::valid);
        elsewhere.retain(Packet::valid);
        (reads, elsewhere)
    }
}

/// A hook payload is read as a stream up to this size; larger ones are dropped.
pub(super) const PAYLOAD_LIMIT: u64 = 64 * 1024 * 1024;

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
    /// `agent_choice`: the model the task's agent works with.
    #[serde(default)]
    model: Field,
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
pub(super) fn read_hook(
    input: impl Read,
    limit: u64,
    owner: &str,
    workspace: &str,
) -> Option<Hook> {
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
            model: None,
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
                && matches!(
                    text(&payload.source).as_deref(),
                    Some("startup" | "resume" | "clear")
                ));
    // N11: `/clear` or `/resume` in the task's terminal moves it to another thread.
    let moved = (root_start && event == "SessionStart")
        .then(|| crate::conversation::conversation_source(text(&payload.source).as_deref()))
        .flatten();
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
        moved: moved.map(str::to_owned),
        place: None,
        copy: None,
    };
    packet.valid().then(|| Hook {
        packet,
        command: payload.tool_input.0,
        cwd: text(&payload.cwd),
        model: text(&payload.model).filter(|m| crate::agent_choice::valid_value(m)),
    })
}

impl Packet {
    /// `agent_choice`: the model or effort the task's agent reported.
    pub(super) fn choice(owner: &str, thread: &str, kind: &str, value: String) -> Self {
        Packet {
            event: "Choice".into(),
            tool: kind.into(),
            text: Some(value),
            unreadable: false,
            ..Self::unreadable(owner, thread)
        }
    }
    /// A `Choice` packet: a kind and a value from the task's own thread, nothing else.
    pub(super) fn valid_choice(&self) -> bool {
        !self.unreadable
            && safe_id(&self.owner, 128)
            && safe_id(&self.thread, 128)
            && self
                .text
                .as_deref()
                .is_some_and(|text| crate::agent_choice::valid_text(&self.tool, text))
            && self.actor.is_empty()
            && self.call.is_none()
            && self.turn.is_none()
            && !self.root_start
            && !self.failed
            && self.file.is_none()
            && self.moved.is_none()
            && self.place.is_none()
            && self.copy.is_none()
    }
}
