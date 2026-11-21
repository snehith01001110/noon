use super::*;

#[test]
fn the_sampler_keeps_pace_with_what_git_status_costs() {
    // SK2a: a fast sample every 2 s; a 1.5 s one every 6 s, with a 6 s
    // deadline; a timed-out one doubles its deadline, up to 10 s.
    let mut pace = Pace::default();
    assert_eq!(
        pace.deadline,
        Duration::from_secs(10),
        "the first's cost is unknown"
    );
    assert_eq!(
        pace.after(Duration::from_millis(100), false),
        Duration::from_secs(2)
    );
    assert_eq!(pace.deadline, Duration::from_secs(2));
    assert_eq!(
        pace.after(Duration::from_millis(1_500), false),
        Duration::from_secs(6)
    );
    assert_eq!(pace.deadline, Duration::from_secs(6));
    assert_eq!(
        pace.after(Duration::from_secs(6), true),
        Duration::from_secs(24)
    );
    assert_eq!(pace.deadline, Duration::from_secs(10));
    pace.after(Duration::from_secs(10), true);
    assert_eq!(pace.deadline, Duration::from_secs(10), "at most 10 s");
    assert_eq!(
        pace.after(Duration::from_millis(200), false),
        Duration::from_secs(2)
    );
    assert_eq!(pace.deadline, Duration::from_secs(2), "back as it recovers");
}
use serde_json::json;
use std::process::Command;
// macOS reports ENOBUFS rather than blocking a Git datagram writer when the
// receiver is temporarily unscheduled. Linux also has a separate packet-
// count cap, so this regression exercises the affected supported platform.
#[cfg(target_os = "macos")]
#[test]
fn trace_socket_retains_completion_through_an_undrained_command_burst() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("trace.sock");
    let receiver = bind_trace_socket(&path).unwrap();
    let sender = UnixDatagram::unbound().unwrap();
    sender.set_nonblocking(true).unwrap();
    let packets: Vec<_> = (0..49)
        .map(|sequence| {
            serde_json::to_vec(&json!({
                "event": if sequence == 48 { "exit" } else { "data" },
                "sequence": sequence,
                "padding": "x".repeat(450)
            }))
            .unwrap()
        })
        .collect();
    // No receive worker runs until the whole command, including its exit,
    // has been sent. This models a scheduler pause without timing sleeps.
    for packet in &packets {
        assert_eq!(sender.send_to(packet, &path).unwrap(), packet.len());
    }
    let mut buffer = [0; PACKET_LIMIT + 1];
    for packet in packets {
        let count = receiver.recv(&mut buffer).unwrap();
        assert_eq!(&buffer[..count], packet);
    }
}
fn fixture() -> (tempfile::TempDir, Binding) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let repo = root.join("source");
    let run = |args: &[&str]| {
        assert!(Command::new(crate::platform::git())
            .args(args)
            .current_dir(&root)
            .output()
            .unwrap()
            .status
            .success())
    };
    run(&["init", "-q", "-b", "main", "source"]);
    run(&[
        "-C",
        "source",
        "-c",
        "user.name=Fixture",
        "-c",
        "user.email=fixture@example.invalid",
        "commit",
        "-qm",
        "fixture",
        "--allow-empty",
    ]);
    run(&[
        "-C",
        "source",
        "worktree",
        "add",
        "-qb",
        "task",
        "../workspace",
    ]);
    let binding = Binding::new(&root.join("workspace"), &repo.join(".git")).unwrap();
    (dir, binding)
}
fn reducer(binding: Binding) -> TraceReducer {
    TraceReducer {
        binding,
        prefix: "atlas-owner/".into(),
        active: BTreeMap::new(),
        completed: BTreeSet::new(),
        disabled: false,
        writing: Default::default(),
    }
}
fn send(r: &mut TraceReducer, sid: &str, event: &str, fields: serde_json::Value) -> Vec<Metadata> {
    let mut v = fields;
    v["sid"] = json!(sid);
    v["event"] = json!(event);
    v["thread"] = json!("main");
    r.accept(&serde_json::to_vec(&v).unwrap())
}
#[test]
fn porcelain_preserves_raw_paths_and_separates_index_and_worktree() {
    let mut raw = b"1 MM N... 100644 100644 100644 abc def path with\nnewline\0? raw-".to_vec();
    raw.extend([0xff, 0]);
    let entries = porcelain(&raw).unwrap();
    assert_eq!(entries[&STANDARD.encode(b"path with\nnewline")], "MM");
    assert_eq!(entries[&STANDARD.encode(b"raw-\xff")], "??");
    let conflict = b"u UU N... 100644 100644 100644 100644 a b c conflict\0";
    assert_eq!(
        porcelain(conflict).unwrap()[&STANDARD.encode(b"conflict")],
        "UU"
    );
    let replacement = b"1 D. N... 100644 000000 000000 abc def old\0? old\0";
    assert_eq!(
        porcelain(replacement).unwrap()[&STANDARD.encode(b"old")],
        "D.+??"
    );
}
#[test]
fn porcelain_refuses_truncation_duplicates_renames_and_unsafe_paths() {
    for raw in [
        &b"? a"[..],
        b"? a\0? a\0",
        b"? ../outside\0",
        b"? .git/config\0",
        b"2 R. unsupported\0",
        b"1 XX N... 1 1 1 a b path\0",
    ] {
        assert!(porcelain(raw).is_err());
    }
    let raw = (0..=FILE_LIMIT)
        .flat_map(|n| format!("? file-{n}\0").into_bytes())
        .collect::<Vec<_>>();
    assert!(porcelain(&raw).is_err());
}
#[test]
fn unchanged_status_never_manufactures_events_and_clean_is_a_transition() {
    let old = BTreeMap::from([("YWJj".into(), "M.".into())]);
    assert!(changes(&old, &old).is_empty());
    let events = changes(&old, &BTreeMap::new());
    assert_eq!(events[0].value, "clean");
    assert_eq!(events[0].file_id.as_deref(), Some("YWJj"));
}
/// A Git alias in the fixture's repository that sleeps `seconds` (a unique
/// argument, so `pgrep` finds only it).
fn slow_alias(binding: &Binding, seconds: &str) {
    assert!(Command::new(crate::platform::git())
        .arg("-C")
        .arg(&binding.root)
        .args(["config", "alias.slow", &format!("!sleep {seconds}")])
        .status()
        .unwrap()
        .success());
}
fn sleeping(seconds: &str) -> bool {
    Command::new("/usr/bin/pgrep")
        .args(["-f", &format!("^sleep {seconds}$")])
        .output()
        .unwrap()
        .status
        .success()
}
#[test]
fn stopping_ends_a_slow_samples_git_at_once() {
    // SK2a review: a supervisor's exit joins its sampler, within the
    // runtime's 3 s; a `git status` taking seconds ends when it stops,
    // its process group too.
    let (_dir, binding) = fixture();
    let seconds = format!("30.{}", std::process::id());
    slow_alias(&binding, &seconds);
    let cancel = crate::inspection::Cancellable::default();
    let worker = {
        let (cancel, root) = (cancel.clone(), binding.root.clone());
        std::thread::spawn(move || {
            cancel.run(|| {
                crate::review::GitReader::for_observation(
                    &root,
                    Instant::now() + Duration::from_secs(20),
                )
                .unwrap()
                .whole_deadline()
                .text(&["slow"])
            })
        })
    };
    let deadline = Instant::now() + Duration::from_secs(5);
    while !sleeping(&seconds) && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(20));
    }
    assert!(sleeping(&seconds), "the slow command runs");
    let stopped = Instant::now();
    cancel.cancel();
    assert!(worker.join().unwrap().is_err());
    assert!(
        stopped.elapsed() < Duration::from_secs(1),
        "{:?}",
        stopped.elapsed()
    );
    std::thread::sleep(Duration::from_millis(100));
    assert!(!sleeping(&seconds), "its process group ended with it");
}
#[test]
fn a_samples_command_may_take_its_whole_deadline() {
    // SK2a review: not the 5 s each command of other readers has, so a
    // 6 s `git status` isn't cut off on every sample.
    let (_dir, binding) = fixture();
    slow_alias(&binding, &format!("5.5{}", std::process::id()));
    let reader = || {
        crate::review::GitReader::for_observation(
            &binding.root,
            Instant::now() + Duration::from_secs(10),
        )
        .unwrap()
    };
    assert!(reader().whole_deadline().text(&["slow"]).is_ok());
    assert!(reader().text(&["slow"]).is_err(), "5 s by default");
}
#[test]
fn binding_detects_pointer_redirection_and_worktree_replacement() {
    let (_dir, binding) = fixture();
    assert!(binding.sample(Pace::MIN_DEADLINE).unwrap().is_empty());
    fs::write(binding.root.join(".git"), "gitdir: /foreign\n").unwrap();
    assert!(binding.check().is_err());
    assert!(binding.sample(Pace::MIN_DEADLINE).is_err());
    fs::write(binding.root.join(".git"), &binding.git_pointer).unwrap();
    assert!(binding.check().is_ok());
    let moved = binding.root.with_extension("old");
    fs::rename(&binding.root, &moved).unwrap();
    fs::create_dir(&binding.root).unwrap();
    fs::write(binding.root.join(".git"), &binding.git_pointer).unwrap();
    assert!(binding.check().is_err());
}
#[test]
fn trace_requires_version_owner_repo_and_excludes_raw_arguments() {
    let (_dir, binding) = fixture();
    let root = binding.root.clone();
    let mut r = reducer(binding);
    let sid = "atlas-owner/process";
    assert!(send(&mut r, sid, "cmd_name", json!({"name":"commit"})).is_empty());
    assert!(send(&mut r, "foreign/process", "version", json!({"evt":"4"})).is_empty());
    send(&mut r, sid, "version", json!({"evt":"4"}));
    send(
        &mut r,
        sid,
        "start",
        json!({"argv":["git","commit","-m","SECRET"]}),
    );
    send(&mut r, sid, "def_repo", json!({"repo":1,"worktree":root}));
    assert!(send(&mut r, sid, "cmd_name", json!({"name":"commit"})).is_empty());
    let git_dir = r.binding.git_dir.clone();
    send(
        &mut r,
        sid,
        "def_param",
        json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
    );
    let start = send(
        &mut r,
        sid,
        "def_param",
        json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":TRACE_ENV_VARS}),
    );
    assert_eq!(start[0].value, "commit:started");
    let finish = send(&mut r, sid, "exit", json!({"code":0}));
    assert_eq!(finish[0].value, "commit:finished");
    assert!(!serde_json::to_string(&finish).unwrap().contains("SECRET"));
    assert!(send(&mut r, sid, "atexit", json!({"code":0})).is_empty());
    assert!(send(&mut r, sid, "version", json!({"evt":"4"})).is_empty());
}
#[test]
fn trace_concurrency_child_sids_failure_and_foreign_repo_are_independent() {
    let (_dir, binding) = fixture();
    let root = binding.root.clone();
    let mut r = reducer(binding);
    for sid in ["atlas-owner/a", "atlas-owner/a/b", "atlas-owner/foreign"] {
        send(&mut r, sid, "version", json!({"evt":"4"}));
        send(&mut r, sid, "cmd_name", json!({"name":"add"}));
        let git_dir = r.binding.git_dir.clone();
        send(
            &mut r,
            sid,
            "def_param",
            json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
        );
        send(
            &mut r,
            sid,
            "def_param",
            json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":TRACE_ENV_VARS}),
        );
        let path = if sid.ends_with("foreign") {
            PathBuf::from("/outside")
        } else {
            root.clone()
        };
        let events = send(&mut r, sid, "def_repo", json!({"repo":1,"worktree":path}));
        assert_eq!(events.len(), usize::from(!sid.ends_with("foreign")));
    }
    assert_eq!(
        send(&mut r, "atlas-owner/a/b", "exit", json!({"code":1}))[0].value,
        "add:failed"
    );
    assert!(send(&mut r, "atlas-owner/foreign", "exit", json!({"code":0})).is_empty());
    assert_eq!(
        send(&mut r, "atlas-owner/a", "exit", json!({"code":0}))[0].value,
        "add:finished"
    );
}
#[test]
fn a_command_whose_process_is_gone_without_its_exit_ends_and_fails() {
    let (_dir, binding) = fixture();
    let root = binding.root.clone();
    let mut r = reducer(binding);
    let writing = Arc::clone(&r.writing);
    // A process that has ended: its id is free (a reuse within the test is
    // vanishingly unlikely).
    let mut child = std::process::Command::new("/usr/bin/true").spawn().unwrap();
    let pid = child.id();
    child.wait().unwrap();
    let alive = std::process::id();
    for (sid, command) in [
        (
            format!("atlas-owner/20261121T000000.000000Z-H00000000-P{pid:08x}"),
            "merge",
        ),
        (
            format!("atlas-owner/20261121T000000.000000Z-H00000000-P{alive:08x}"),
            "checkout",
        ),
    ] {
        send(&mut r, &sid, "version", json!({"evt":"4"}));
        send(&mut r, &sid, "cmd_name", json!({"name":command}));
        let git_dir = r.binding.git_dir.clone();
        send(
            &mut r,
            &sid,
            "def_param",
            json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
        );
        send(
            &mut r,
            &sid,
            "def_param",
            json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":TRACE_ENV_VARS}),
        );
        assert_eq!(
            send(&mut r, &sid, "def_repo", json!({"repo":1,"worktree":root}))[0].value,
            format!("{command}:started")
        );
    }
    assert!(writing.writing(Instant::now()));
    let gone = r.gone_now();
    let reaped = r.reap(&gone);
    assert_eq!(
        reaped.iter().map(|m| m.value.as_str()).collect::<Vec<_>>(),
        ["merge:failed"]
    );
    // The live one still counts; once it exits, the settle is all that is left.
    assert!(writing.writing(Instant::now()));
    let live = format!("atlas-owner/20261121T000000.000000Z-H00000000-P{alive:08x}");
    send(&mut r, &live, "exit", json!({"code":0}));
    assert!(
        !writing.writing(Instant::now() + crate::git_writing::settle() + Duration::from_millis(1))
    );
    let gone = r.gone_now();
    assert!(r.reap(&gone).is_empty());
    // A dead process whose `exit` was still queued when it was found gone: the
    // queue is read before the reap, so it finishes, and isn't reaped.
    let late = format!("atlas-owner/20261121T000000.000000Z-H00000001-P{pid:08x}");
    send(&mut r, &late, "version", json!({"evt":"4"}));
    send(&mut r, &late, "cmd_name", json!({"name":"commit"}));
    let git_dir = r.binding.git_dir.clone();
    send(
        &mut r,
        &late,
        "def_param",
        json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
    );
    send(
        &mut r,
        &late,
        "def_param",
        json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":TRACE_ENV_VARS}),
    );
    send(&mut r, &late, "def_repo", json!({"repo":1,"worktree":root}));
    let gone = r.gone_now();
    assert_eq!(gone, std::slice::from_ref(&late));
    assert_eq!(
        send(&mut r, &late, "exit", json!({"code":0}))[0].value,
        "commit:finished"
    );
    assert!(r.reap(&gone).is_empty(), "already finished");
    assert_eq!(
        sid_pid("a/b/20261121T000000.000000Z-Hff-P0000002a"),
        Some(42)
    );
    assert_eq!(sid_pid("atlas-owner/no-pid"), None);
}
#[test]
fn trace_input_tracking_and_lifetime_bounds_fail_advisory() {
    let (_dir, binding) = fixture();
    let mut r = reducer(binding.clone());
    assert_eq!(
        r.accept(&vec![b'x'; PACKET_LIMIT + 1])[0].value,
        "packet_limit"
    );
    assert!(r.disabled);
    assert!(send(
        &mut r,
        "atlas-owner/after-gap",
        "version",
        json!({"evt":"4"})
    )
    .is_empty());
    let mut r = reducer(binding);
    assert!(r.accept(b"not JSON").is_empty());
    send(&mut r, "atlas-owner/wrong", "version", json!({"evt":"5"}));
    assert!(r.active.is_empty());
    for n in 0..TRACKING_LIMIT {
        send(
            &mut r,
            &format!("atlas-owner/{n}"),
            "version",
            json!({"evt":"4"}),
        );
    }
    assert_eq!(
        send(
            &mut r,
            "atlas-owner/overflow",
            "version",
            json!({"evt":"4"})
        )[0]
        .value,
        "tracking_limit"
    );
    assert!(r.disabled && r.active.is_empty());
}
#[test]
fn concurrent_completions_cannot_overrun_lifetime_tracking() {
    let (_dir, binding) = fixture();
    let mut r = reducer(binding);
    for n in 0..4095 {
        r.completed.insert(format!("atlas-owner/old-{n}"));
    }
    for sid in ["atlas-owner/a", "atlas-owner/b"] {
        send(&mut r, sid, "version", json!({"evt":"4"}));
    }
    let mut events = send(&mut r, "atlas-owner/a", "exit", json!({"code":0}));
    events.extend(send(&mut r, "atlas-owner/b", "exit", json!({"code":0})));
    assert!(
        r.completed.len() <= 4096,
        "completed SIDs exceeded the lifetime bound"
    );
    assert!(r.disabled && r.active.is_empty());
    assert!(events.iter().any(|e| e.value == "tracking_limit"));
    assert!(send(&mut r, "atlas-owner/new", "version", json!({"evt":"4"})).is_empty());
}
#[test]
fn trace_requires_complete_environment_and_rejects_repository_redirection() {
    let (_dir, binding) = fixture();
    let root = binding.root.clone();
    let mut r = reducer(binding);
    for (n, param) in [
        "GIT_DIR",
        "GIT_COMMON_DIR",
        "GIT_WORK_TREE",
        "GIT_INDEX_FILE",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
        "missing",
        "changed",
    ]
    .iter()
    .enumerate()
    {
        let sid = format!("atlas-owner/{n}");
        send(&mut r, &sid, "version", json!({"evt":"4"}));
        send(&mut r, &sid, "def_repo", json!({"repo":1,"worktree":root}));
        assert!(send(&mut r, &sid, "cmd_name", json!({"name":"status"})).is_empty());
        if *param != "GIT_DIR" {
            let git_dir = r.binding.git_dir.clone();
            send(
                &mut r,
                &sid,
                "def_param",
                json!({"scope":"command","param":"GIT_DIR","value":git_dir}),
            );
        }
        if *param != "missing" {
            if *param != "changed" {
                send(
                    &mut r,
                    &sid,
                    "def_param",
                    json!({"scope":"command","param":param,"value":"SECRET_FOREIGN_PATH"}),
                );
            }
            let list = if *param == "changed" {
                "GIT_TRACE2_ENV_VARS"
            } else {
                TRACE_ENV_VARS
            };
            assert!(send(
                &mut r,
                &sid,
                "def_param",
                json!({"scope":"command","param":"GIT_TRACE2_ENV_VARS","value":list})
            )
            .is_empty());
        }
        assert!(send(&mut r, &sid, "exit", json!({"code":0})).is_empty());
    }
}
#[test]
fn git_contract_rejects_content_and_cross_source_kinds() {
    assert!(valid("git_status", "file_state", ".M"));
    assert!(valid("git_trace2", "git_operation", "merge:failed"));
    for (source, kind, value) in [
        ("git_trace2", "file_state", ".M"),
        ("git_status", "git_operation", "commit:finished"),
        ("git_trace2", "git_operation", "git commit -m SECRET"),
        ("git_status", "file_state", "?? secret"),
        ("git_status", "file_state", ".."),
    ] {
        assert!(!valid(source, kind, value));
    }
}
