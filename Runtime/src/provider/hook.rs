//! The Claude Code hook command (`atlas-runtime claude-event`): reads one hook
//! payload, sends its packets to the task's socket and prints what Noon tells
//! the agent (moved out of `provider.rs` whole, XP4).
use super::*;
use crate::hook_limit::{Answer, Progress};

/// The hook's work, run by `hook_limit::run`: its events are sent here, what it
/// tells the agent is returned.
pub fn forward_hook(progress: &mut Progress) -> Result<Option<Answer>> {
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
        return Ok(None);
    };
    if moved.is_none() {
        // The last move's packet was lost: it goes first, or this event would be
        // taken for the conversation before.
        if let Some((source, id)) = crate::conversation::untold(folder) {
            let packet = HookEvent {
                session_id: args[3].clone(),
                event: "SessionStart".into(),
                tool: source.into(),
                actor: String::new(),
                call_id: None,
                file_id: None,
                successful: false,
                background: 0,
                commands: 0,
                text: None,
                conversation: Some(id),
                place: None,
                copy: None,
            };
            if send_packets(&args[2], [packet]).is_ok_and(|sent| sent > 0) {
                crate::conversation::told(folder);
            }
        }
    }
    let name = if event == "Notification" {
        value["notification_type"].as_str().unwrap_or("")
    } else {
        event
    };
    let agent = match value.get("agent_id") {
        None | Some(Value::Null) => "",
        Some(Value::String(id)) => id.as_str(),
        // A malformed child identity must never become a root event.
        _ => return Ok(None),
    };
    if event == "PostToolBatch" {
        send_packets(&args[2], batch_packets(&value, &args[3], agent))?;
        return Ok(None);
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
            _ => return Ok(None),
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
    let mut packet = HookEvent {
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
        place: None,
        copy: None,
    };
    // N10: a file tool's path in another checkout of this repository; XP4:
    // a file of any imported project, with its place. The projects are read
    // only for a path outside the workspace.
    let kind = match tool {
        "Read" => "read",
        "Edit" | "Write" => "edit",
        _ => "search",
    };
    let workspace = Path::new(&args[4]);
    let cwd = value["cwd"].as_str().map(Path::new);
    // XP8: a file in one of the task's own copies is an ordinary read, search
    // or edit there, under the copy (no database read).
    let projects = crate::place::Lazy::with_copies(crate::place::copies_from_env());
    if packet.file_id.is_none() {
        if let Some((copy, id)) = path.and_then(|p| crate::place::in_copy(&projects.1, cwd, p)) {
            packet.file_id = Some(id);
            packet.copy = Some(copy);
        }
    }
    let unscoped = path.filter(|_| packet.file_id.is_none());
    let place = unscoped.and_then(|p| crate::place::file_tool(&projects, workspace, cwd, p));
    let outside = unscoped
        .filter(|_| place.is_none())
        .and_then(|p| crate::outside::elsewhere_in_repository(workspace, cwd, p).then_some(kind));
    let elsewhere = |kind: &str, place: Option<crate::place::Place>| HookEvent {
        session_id: args[3].clone(),
        event: "Outside".into(),
        tool: kind.into(),
        actor: agent.into(),
        call_id: call_id.map(str::to_owned),
        successful: true,
        file_id: place.as_ref().map(|p| p.file_id.clone()),
        background: 0,
        commands: 0,
        text: None,
        conversation: None,
        place: place.map(|p| p.at),
        copy: None,
    };
    let mut packets = vec![packet];
    // MG10: a prompt that is another session's message: which process sent it.
    let message = value["prompt"].as_str().filter(|_| agent.is_empty());
    if let Some(from) = message.and_then(crate::messages::sender) {
        packets.push(HookEvent {
            session_id: args[3].clone(),
            event: "Message".into(),
            tool: String::new(),
            actor: String::new(),
            call_id: None,
            successful: false,
            file_id: None,
            background: 0,
            commands: 0,
            text: Some(from.to_string()),
            conversation: None,
            place: None,
            copy: None,
        });
    }
    if let Some(place) = place {
        packets.push(elsewhere(kind, Some(place)));
    } else if let Some(kind) = outside {
        packets.push(elsewhere(kind, None));
    }
    if successful && tool == "Bash" {
        if let Some(command) = value["tool_input"]["command"].as_str() {
            let (inside, places) = crate::place::shell_reads(&projects, command, cwd, workspace);
            for (access, file, copy) in inside {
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
                    place: None,
                    copy,
                });
            }
            for (access, place) in places {
                let kind = match access {
                    crate::shell_reads::Access::Read => "read",
                    crate::shell_reads::Access::Search => "search",
                };
                packets.push(elsewhere(kind, Some(place)));
            }
            for place in crate::place::shell_writes(&projects, command, cwd, workspace) {
                packets.push(elsewhere("edit", Some(place)));
            }
        }
    }
    // AC2: what the agent is told, after its own packets: the shell
    // command's plainly read files, or the moment its payload names.
    let shell: Vec<String> = packets
        .iter()
        .filter(|p| p.event == "ShellRead" || p.event == "ShellSearch")
        // A read in one of the task's copies isn't a path of its own project (XP10).
        .filter(|p| p.copy.is_none())
        .filter_map(|p| crate::agents::facts::decode_path(p.file_id.as_deref()?))
        .collect();
    // XP10: otherwise a copy's files (told from its project's facts), otherwise
    // an edit of a project's own folder (told once).
    let in_copy = packets.iter().find_map(|p| p.copy.clone()).map(|copy| {
        let paths: Vec<String> = packets
            .iter()
            .filter(|p| p.copy.as_ref() == Some(&copy))
            .filter_map(|p| crate::agents::facts::decode_path(p.file_id.as_deref()?))
            .collect();
        (copy, paths)
    });
    let original = packets.iter().find_map(|p| {
        let place = p
            .place
            .as_ref()
            .filter(|place| place.checkout == crate::place::Checkout::Folder)?;
        (p.event == "Outside" && p.tool == "edit")
            .then(|| {
                Some((
                    place.project.clone(),
                    crate::agents::facts::decode_path(p.file_id.as_deref()?)?,
                ))
            })
            .flatten()
    });
    let has_moved = packets[0].conversation.is_some();
    let sent = send_packets(&args[2], packets);
    if has_moved && sent.is_ok_and(|sent| sent > 0) {
        crate::conversation::told(folder);
    }
    progress.events_sent();
    if agent.is_empty() {
        let _ = send_packets(&args[2], choice_packets(&value, &args[3], event));
    }
    use crate::agents::hooks::Moment;
    let moment = if shell.is_empty() {
        crate::agents::hooks::own(crate::agents::hooks::claude_moment(
            &value,
            Path::new(&args[4]),
        ))
    } else {
        Some(Moment::Read(shell))
    }
    .or_else(|| crate::agents::hooks::claude_copy_moment(&value, &projects.1))
    .or_else(|| {
        let (copy, paths) = in_copy?;
        let copy = projects.1.iter().find(|c| c.session_id == copy)?.clone();
        Some(Moment::InCopy { copy, paths })
    })
    .or_else(|| {
        let (project, path) = original?;
        let name = projects
            .get()
            .and_then(|p| p.name(&project))
            .unwrap_or("another project")
            .to_owned();
        Some(Moment::OriginalEdit {
            project,
            name,
            path,
            workspace: args[4].clone(),
        })
    })
    .or_else(|| crate::agents::hooks::shell_command(&value, Path::new(&args[4])))
    .or_else(|| crate::agents::hooks::finished_tool(event));
    Ok(moment.and_then(|moment| tell(&args[2], &args[3], agent, event, moment)))
}

/// AC2: the agent's brief, delta or notes, to print as the hook's one line of
/// output and record as one `advice` packet each. Nothing on any failure.
/// `agent` is the subagent whose hook this is, empty for the main agent.
fn tell(
    endpoint: &str,
    session: &str,
    agent: &str,
    event: &str,
    moment: crate::agents::hooks::Moment,
) -> Option<Answer> {
    let folder = Path::new(endpoint).parent()?;
    let mut context = crate::agents::hooks::Context::from_env(session, folder)?;
    // MG1: a subagent's hook never uses up its task's news.
    context.caller = agent.to_owned();
    let reply = crate::agents::hooks::reply(event, moment, &context)?;
    let packets = reply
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
            place: None,
            copy: None,
        })
        .filter_map(datagram)
        .collect();
    Some(Answer::new(&context, reply, endpoint, packets))
}

/// `agent_choice`: the effort Claude Code's payload names, and its saved model at
/// a session's start and a turn's end (`/model` reaches no hook).
fn choice_packets(value: &Value, session: &str, event: &str) -> Vec<HookEvent> {
    let saved = matches!(event, "SessionStart" | "Stop")
        .then(crate::agent_choice::claude_saved_model)
        .flatten();
    [
        ("effort", crate::agent_choice::claude_effort(value)),
        ("saved_model", saved),
    ]
    .into_iter()
    .filter_map(|(kind, choice)| {
        Some(HookEvent {
            session_id: session.into(),
            event: "Choice".into(),
            tool: kind.into(),
            actor: String::new(),
            call_id: None,
            successful: false,
            file_id: None,
            background: 0,
            commands: 0,
            text: Some(choice?),
            conversation: None,
            place: None,
            copy: None,
        })
    })
    .collect()
}

pub(super) fn batch_packets(value: &Value, session_id: &str, actor: &str) -> Vec<HookEvent> {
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
                place: None,
                copy: None,
            };
            valid_packet(&packet).then_some(packet)
        })
        .collect()
}

/// Agents still working in the background when the main agent's turn ends, from the
/// Stop payload's `background_tasks` (Claude Code lists subagents there under their
/// `agent_id`). Shells and monitors are counted apart (`background_commands`);
/// teammates don't count. Absent on older versions: 0.
pub(super) fn background_agents(value: &Value) -> u16 {
    running_tasks(value, &["subagent", "workflow"])
}

/// Commands still running in the background when the main agent's turn ends: the
/// Stop payload's shells and monitors. Only the count leaves the hook, never the
/// command. Absent on older versions: 0.
pub(super) fn background_commands(value: &Value) -> u16 {
    running_tasks(value, &["shell", "monitor"])
}

pub(super) fn running_tasks(value: &Value, types: &[&str]) -> u16 {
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

pub(super) fn send_packets(
    endpoint: &str,
    packets: impl IntoIterator<Item = HookEvent>,
) -> Result<usize> {
    let socket = UnixDatagram::unbound()?;
    socket.connect(endpoint)?;
    // One budget for the whole batch, not 100 ms per call. A dropped suffix
    // leaves outstanding attention conservative; it cannot affect the PTY.
    let deadline = Instant::now() + Duration::from_millis(100);
    let mut sent = 0;
    for packet in packets {
        let Some(packet) = datagram(packet) else {
            continue;
        };
        let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
            break;
        };
        socket.set_write_timeout(Some(remaining.max(Duration::from_millis(1))))?;
        if !send_by(deadline, || socket.send(packet.as_bytes()))? {
            break;
        }
        sent += 1;
    }
    // No stdout and always exit 0 in main: the observer cannot approve, deny,
    // block, or add instructions to a Claude interaction.
    Ok(sent)
}

/// A packet as sent; without its file when it's too long with it.
fn datagram(mut packet: HookEvent) -> Option<String> {
    if !valid_packet(&packet) {
        return None;
    }
    let mut text = serde_json::to_string(&packet).ok()?;
    if text.len() > PACKET_BYTES {
        packet.file_id = None;
        text = serde_json::to_string(&packet).ok()?;
    }
    (text.len() <= PACKET_BYTES).then_some(text)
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
