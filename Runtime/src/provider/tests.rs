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
        conversation: None,
        place: None,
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
fn a_new_conversation_resets_the_observer_and_resume_continues_it() {
    let moved = HookEvent {
        tool: "clear".into(),
        call_id: None,
        successful: false,
        conversation: Some("new-conversation".into()),
        ..event("SessionStart", "")
    };
    assert!(valid_packet(&moved));
    for bad in [
        HookEvent {
            tool: "startup".into(),
            ..moved_copy(&moved)
        },
        HookEvent {
            actor: "child".into(),
            ..moved_copy(&moved)
        },
        HookEvent {
            conversation: Some("a/b".into()),
            ..moved_copy(&moved)
        },
        HookEvent {
            event: "Stop".into(),
            ..moved_copy(&moved)
        },
        HookEvent {
            call_id: Some("a".into()),
            ..moved_copy(&moved)
        },
        HookEvent {
            tool: "clear".into(),
            conversation: None,
            ..moved_copy(&moved)
        },
    ] {
        assert!(!valid_packet(&bad));
    }
    let activity = activity_for(&moved).unwrap();
    assert_eq!(
        (activity.kind.as_str(), activity.value.as_str()),
        (crate::conversation::KIND, "clear")
    );
    assert!(activity_for(&event("SessionStart", "")).is_none());

    let mut observer = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
    observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
    observer.reduce(tool_event("PreToolUse", "Bash", Some("a"), ""));
    observer.reduce(tool_event("PermissionRequest", "Bash", Some("a"), ""));
    assert_eq!(observer.state, "approval");
    let endpoint = observer
        .directory
        .path()
        .join("events.sock")
        .to_string_lossy()
        .into_owned();
    send_packets(
        &endpoint,
        vec![HookEvent {
            session_id: "fixture".into(),
            ..moved_copy(&moved)
        }],
    )
    .unwrap();
    let mut seen = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(5);
    while seen.len() < 2 && Instant::now() < deadline {
        seen.extend(observer.poll());
        std::thread::sleep(Duration::from_millis(2));
    }
    // N11 review: not kept for Resume until the cleared conversation's first
    // prompt (Claude Code saves it then), which keeps it once.
    assert!(
        matches!(&seen[..], [Update::Activity(a), Update::State(state)]
        if a.kind == crate::conversation::KIND && state == "ready")
    );
    let prompt = |actor: &str| HookEvent {
        call_id: None,
        tool: String::new(),
        successful: false,
        actor: actor.into(),
        ..event("UserPromptSubmit", "")
    };
    send_packets(&endpoint, vec![prompt("child"), prompt(""), prompt("")]).unwrap();
    let mut saved = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline && saved.len() < 3 {
        saved.extend(observer.poll());
        std::thread::sleep(Duration::from_millis(2));
    }
    let kept: Vec<_> = saved
        .iter()
        .filter_map(|u| match u {
            Update::Conversation(id) => Some(id.as_str()),
            _ => None,
        })
        .collect();
    assert_eq!(kept, ["new-conversation"]);
    // A `/resume` names a conversation that exists: kept at once.
    let resumed = HookEvent {
        tool: "resume".into(),
        conversation: Some("older-conversation".into()),
        ..moved_copy(&moved)
    };
    send_packets(&endpoint, vec![resumed]).unwrap();
    let mut seen = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline && !seen.iter().any(|u| matches!(u, Update::Conversation(_))) {
        seen.extend(observer.poll());
        std::thread::sleep(Duration::from_millis(2));
    }
    assert!(seen
        .iter()
        .any(|u| matches!(u, Update::Conversation(id) if id == "older-conversation")));
    assert!(!valid_packet(&HookEvent {
        conversation: Some("--dangerously-skip-permissions".into()),
        ..moved_copy(&moved)
    }));
    assert!(observer.pending.is_empty() && observer.active_tools.is_empty());
    // After a restart: the saved conversation is resumed and followed.
    let data = tempfile::tempdir().unwrap();
    assert_eq!(
        crate::conversation::saved_conversation(data.path(), "fixture"),
        None
    );
    crate::conversation::save_conversation(data.path(), "fixture", "new-conversation").unwrap();
    assert!(crate::conversation::save_conversation(data.path(), "fixture", "a b").is_err());
    assert!(crate::conversation::conversation_path(data.path(), "../x").is_none());
    let mut resumed = ClaudeObserver::new("fixture", Path::new("/fixture"), true).unwrap();
    assert_eq!(
        resumed.resume_args().last().map(String::as_str),
        Some("fixture")
    );
    resumed
        .continue_conversation(
            &crate::conversation::saved_conversation(data.path(), "fixture").unwrap(),
        )
        .unwrap();
    assert_eq!(
        resumed.resume_args().last().map(String::as_str),
        Some("new-conversation")
    );
    assert_eq!(
        crate::conversation::current_conversation(resumed.directory.path()).as_deref(),
        Some("new-conversation")
    );
}

fn moved_copy(event: &HookEvent) -> HookEvent {
    serde_json::from_slice(&serde_json::to_vec(event).unwrap()).unwrap()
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
    let id = |i: usize| base64::engine::general_purpose::STANDARD.encode(format!("src/f{i}.rs"));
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
        conversation: None,
        place: None,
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
        conversation: None,
        place: None,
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
        conversation: None,
        place: None,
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
        assert_eq!(crate::tools::batch_supported(&program), supported);
        let observer = ClaudeObserver::new("fixture", Path::new("/fixture"), supported).unwrap();
        let config: Value = serde_json::from_slice(
            &std::fs::read(observer.directory.path().join("hooks/hooks.json")).unwrap(),
        )
        .unwrap();
        assert_eq!(config["hooks"].get("PostToolBatch").is_some(), supported);
        assert!(config["hooks"]["PostToolBatch"][0].get("matcher").is_none());
        assert!(config["hooks"].get("PermissionRequest").is_some());
    }
    assert!(!crate::tools::batch_supported(
        &directory.path().join("absent")
    ));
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

/// XP4: an `Outside` packet names a file exactly when it names a place in an
/// imported project; a place on any other packet is refused; the activity keeps
/// both.
#[test]
fn outside_packets_with_a_place_name_its_file() {
    let place = crate::place::PlaceRef {
        project: "other".into(),
        checkout: crate::place::Checkout::Other,
    };
    let outside = |file: Option<&str>, place: Option<crate::place::PlaceRef>| HookEvent {
        session_id: "fixture".into(),
        event: "Outside".into(),
        tool: "edit".into(),
        actor: String::new(),
        call_id: Some("call".into()),
        successful: true,
        file_id: file.map(str::to_owned),
        background: 0,
        commands: 0,
        text: None,
        conversation: None,
        place,
    };
    let event = outside(Some("YS5ydw=="), Some(place.clone()));
    assert!(valid_packet(&event));
    let activity = activity_for(&event).unwrap();
    assert_eq!(activity.kind, "outside");
    assert_eq!(activity.file_id.as_deref(), Some("YS5ydw=="));
    assert_eq!(activity.place, Some(place.clone()));
    assert!(!valid_packet(&outside(None, Some(place.clone()))));
    assert!(!valid_packet(&outside(Some("YS5ydw=="), None)));
    assert!(!valid_packet(&outside(
        Some("YS5ydw=="),
        Some(crate::place::PlaceRef {
            project: "bad\nid".into(),
            checkout: crate::place::Checkout::Folder
        })
    )));
    let mut read = outside(Some("YS5ydw=="), Some(place));
    read.event = "PostToolUse".into();
    read.tool = "Read".into();
    assert!(!valid_packet(&read));
}
