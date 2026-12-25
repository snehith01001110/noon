use super::*;
use atlas_syntax::toml_io;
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
        moved: None,
        place: None,
        copy: None,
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
fn clear_or_resume_moves_the_task_to_its_new_thread_and_nothing_else_does() {
    // N11: `/clear` in Codex's terminal starts another thread.
    let (workspace, mut o) = working();
    o.accept(packet("PreToolUse", "", Some("a")));
    o.accept(packet("PermissionRequest", "", Some("a")));
    assert_eq!(o.state, "approval");
    let start = |source: &str, cwd: &Path, agent: Option<&str>| {
        let mut value = serde_json::json!({"hook_event_name":"SessionStart","session_id":"new-thread",
                                           "source":source,"cwd":cwd});
        if let Some(agent) = agent {
            value["agent_id"] = serde_json::json!(agent);
        }
        read_hook(
            value.to_string().as_bytes(),
            PAYLOAD_LIMIT,
            "atlas-owner",
            &workspace.path().to_string_lossy(),
        )
        .unwrap()
        .packet
    };
    let elsewhere = tempfile::tempdir().unwrap();
    // A nested agent's start, a subagent's, one in another folder, a compaction.
    for p in [
        start("startup", workspace.path(), None),
        start("clear", workspace.path(), Some("child")),
        start("clear", elsewhere.path(), None),
        start("compact", workspace.path(), None),
    ] {
        assert!(p.moved.is_none());
        assert!(o.accept(p).is_empty());
    }
    assert_eq!(o.thread.as_deref(), Some("provider-thread"));
    let moved = start("clear", workspace.path(), None);
    assert_eq!(moved.moved.as_deref(), Some("clear"));
    let updates = o.accept(moved);
    assert_eq!(activities(&updates), [crate::conversation::KIND]);
    assert_eq!(
        (o.thread.as_deref(), o.state.as_str()),
        (Some("new-thread"), "ready")
    );
    assert!(o.pending.is_empty() && o.active.is_empty());
    // The old thread is gone; the new one's turns count.
    assert!(o.accept(packet("Stop", "", None)).is_empty());
    let mut prompt = packet("UserPromptSubmit", "", None);
    prompt.thread = "new-thread".into();
    o.accept(prompt);
    assert_eq!(o.state, "working");
    // A moved mark only on a root SessionStart.
    let mut forged = packet("Stop", "", None);
    forged.moved = Some("clear".into());
    assert!(!forged.valid());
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
    assert_eq!(args.len(), 19);
    // PL6: the title option comes after the hooks.
    assert_eq!(
        &args[15..17],
        ["-c", r#"tui.terminal_title=["thread-title"]"#]
    );
    for pair in args[1..15].chunks(2) {
        assert_eq!(pair[0], "-c");
        let config: toml_io::Value = pair[1].parse().unwrap();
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
    let known = "case \"$1\" in --version) echo 'codex-cli 0.160.0';; --no-daemon) echo '--no-daemon --config [PROMPT]';; features) echo 'hooks stable true';; esac";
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
    std::fs::write(
        &fake,
        format!(
            "#!/bin/sh\n(/bin/sleep 0.1; echo leaked > '{}') >/dev/null 2>&1 &\necho codex-cli\n",
            marker.display()
        ),
    )
    .unwrap();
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
                    &["--no-daemon", "--help"][..],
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
                        ["--no-daemon", "--help"] => "--config [PROMPT]",
                        ["features", "list"] => "hooks stable true",
                        _ => unreachable!(),
                    }
                    .into(),
                )
            },
        );
        assert_eq!(
            supported.is_some(),
            expected,
            "stage durations {durations:?}"
        );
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
                        ["--no-daemon", "--help"] => "[PROMPT]",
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
                        ["--no-daemon", "--help"] => help,
                        _ => panic!("terminal support must not probe hooks"),
                    }
                    .into(),
                )
            },
        )
    };
    let help = "Usage: codex [OPTIONS] [PROMPT]";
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
        check("codex-cli 0.163.0", "Usage: codex [OPTIONS]"),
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
    let known = "case \"$1\" in --version) /bin/sleep 0.2; echo 'codex-cli 0.160.0';; --no-daemon) echo '--no-daemon --config [PROMPT]';; features) echo 'hooks stable true';; esac";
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

/// XP4: an `Outside` packet has a file and a place; its activity keeps both.
#[test]
fn outside_packets_name_a_file_and_its_place() {
    let place = crate::place::PlaceRef {
        project: "other".into(),
        checkout: crate::place::Checkout::Folder,
    };
    let mut outside = packet("Outside", "", Some("call"));
    outside.tool = "edit".into();
    outside.root_start = false;
    outside.file = Some("YS5ydw==".into());
    outside.place = Some(place.clone());
    assert!(outside.valid());
    let mut fileless = outside.clone();
    fileless.file = None;
    assert!(!fileless.valid());
    let mut placeless = outside.clone();
    placeless.place = None;
    assert!(!placeless.valid());
    let mut stray = packet("PostToolUse", "", Some("call"));
    stray.place = Some(place);
    assert!(!stray.valid());
    let (_dir, mut observer) = working();
    let updates = observer.accept(outside);
    let Some(Update::Activity(activity)) = updates.first() else {
        panic!("no activity");
    };
    assert_eq!(
        (activity.kind.as_str(), activity.value.as_str()),
        ("outside", "edit")
    );
    assert!(activity.file_id.is_some() && activity.place.is_some());
}

#[test]
fn an_answered_approval_is_at_work_from_the_answer_on() {
    let (_workspace, mut o) = working();
    for call in ["a", "b"] {
        o.accept(packet("PreToolUse", "", Some(call)));
        o.accept(packet("PermissionRequest", "", None));
    }
    // An approval no tool start was seen for: only the turn's end or an answer clears it.
    o.accept(packet("PermissionRequest", "child", None));
    o.typed(b"\x1b[B");
    for left in ["approval", "approval", "working"] {
        assert_eq!(o.state, "approval");
        o.typed(b"y");
        assert_eq!(o.state, left);
    }
    let said: Vec<_> = o.poll();
    assert!(matches!(&said[..], [Update::State(s)] if s == "working"));
    // Left with Esc: Codex's own hook says that the turn is over.
    o.accept(packet("PermissionRequest", "", None));
    o.typed(b"\x1b");
    o.accept(packet("Interrupt", "", None));
    assert_eq!(o.state, "ready");
}
