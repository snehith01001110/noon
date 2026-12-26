use super::*;
use base64::{engine::general_purpose::STANDARD, Engine};
use std::os::unix::fs::symlink;

fn id(path: &str) -> Value {
    json!(STANDARD.encode(path.as_bytes()))
}

#[test]
fn requests_are_checked_before_any_work() {
    let (session, operation) = Operation::parse(
        "session.git.stage",
        &json!({"id":"s","paths":[id("a.txt"), json!(format!("untracked:{}", STANDARD.encode("b"))), id("a.txt")]}),
    )
    .unwrap();
    assert_eq!(session, "s");
    match operation.unwrap() {
        Operation::Stage { paths, unstage } => {
            assert_eq!(paths, vec![b"a.txt".to_vec(), b"b".to_vec()]);
            assert!(!unstage);
        }
        other => panic!("{other:?}"),
    }
    for bad in ["../x", "/etc/passwd", ".git/config", "a/.GIT/x", "a//b"] {
        let (_, operation) =
            Operation::parse("session.git.stage", &json!({"id":"s","paths":[id(bad)]})).unwrap();
        let refusal = operation.unwrap_err();
        assert_eq!(refusal["reason"], "path_invalid", "{bad}");
        assert_eq!(refusal["result"], "refused");
    }
    let (_, operation) = Operation::parse(
        "session.git.stage",
        &json!({"id":"s","paths":["not base64!"]}),
    )
    .unwrap();
    assert_eq!(operation.unwrap_err()["reason"], "path_invalid");
    let too_many: Vec<Value> = (0..=PATHS_LIMIT).map(|i| id(&format!("f{i}"))).collect();
    assert!(Operation::parse("session.git.stage", &json!({"id":"s","paths":too_many})).is_err());
    assert!(Operation::parse("session.git.stage", &json!({"id":"s","paths":[]})).is_err());
    assert!(Operation::parse(
        "session.git.stage",
        &json!({"id":"s","paths":[id("a")],"extra":1})
    )
    .is_err());
    // Discard needs explicit confirmation.
    assert!(Operation::parse("session.git.discard", &json!({"id":"s","paths":[id("a")]})).is_err());
    assert!(Operation::parse(
        "session.git.discard",
        &json!({"id":"s","paths":[id("a")],"confirmed":false})
    )
    .is_err());
    assert!(Operation::parse(
        "session.git.discard",
        &json!({"id":"s","paths":[id("a")],"confirmed":true})
    )
    .unwrap()
    .1
    .is_ok());
    // Commit messages: non-blank, bounded, no NUL.
    for bad in ["", "  \n\t", "a\0b"] {
        assert!(
            Operation::parse("session.git.commit", &json!({"id":"s","message":bad})).is_err(),
            "{bad:?}"
        );
    }
    let long = "x".repeat(MESSAGE_LIMIT + 1);
    assert!(Operation::parse("session.git.commit", &json!({"id":"s","message":long})).is_err());
    match Operation::parse(
        "session.git.commit",
        &json!({"id":"s","message":"Fix it\n\nBody","skip_hooks":true}),
    )
    .unwrap()
    .1
    .unwrap()
    {
        Operation::Commit {
            message,
            skip_hooks,
        } => assert!(message.starts_with("Fix it") && skip_hooks),
        other => panic!("{other:?}"),
    }
}

#[test]
fn parents_must_be_real_folders_but_may_be_missing() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let outside = tempfile::tempdir().unwrap();
    std::fs::create_dir(root.join("real")).unwrap();
    std::fs::write(root.join("file"), "x").unwrap();
    symlink(outside.path(), root.join("linked")).unwrap();
    assert_eq!(parent_problem(&root, b"real/a"), None);
    assert_eq!(parent_problem(&root, b"gone/deeper/a"), None);
    assert_eq!(parent_problem(&root, b"top"), None);
    assert_eq!(parent_problem(&root, b"linked/a"), Some("parent_link"));
    assert_eq!(parent_problem(&root, b"file/a"), Some("parent_not_folder"));
    // The last component is never followed.
    assert_eq!(parent_problem(&root, b"linked"), None);
}

#[test]
fn removal_takes_files_and_links_never_folders_or_link_targets() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let secret = outside.path().join("secret");
    std::fs::write(&secret, "keep").unwrap();
    std::fs::create_dir_all(root.join("sub/folder")).unwrap();
    std::fs::write(root.join("sub/file"), "x").unwrap();
    symlink(&secret, root.join("leaf")).unwrap();
    symlink(outside.path(), root.join("linked")).unwrap();
    unsafe {
        let fifo = CString::new(root.join("fifo").as_os_str().as_bytes()).unwrap();
        assert_eq!(libc::mkfifo(fifo.as_ptr(), 0o600), 0);
    }
    assert_eq!(remove_entry(&root, b"sub/file"), Ok(()));
    assert!(!root.join("sub/file").exists());
    assert_eq!(remove_entry(&root, b"leaf"), Ok(()));
    assert!(root.join("leaf").symlink_metadata().is_err());
    assert_eq!(std::fs::read_to_string(&secret).unwrap(), "keep");
    assert_eq!(remove_entry(&root, b"linked/secret"), Err("parent_link"));
    assert!(secret.exists());
    assert_eq!(remove_entry(&root, b"sub/folder"), Err("folder"));
    assert_eq!(remove_entry(&root, b"fifo"), Err("not_a_file"));
    assert_eq!(remove_entry(&root, b"sub/gone"), Err("missing"));
    assert_eq!(remove_entry(&root, b"gone/x"), Err("missing"));
}

const QUICK: Stop = Stop {
    interrupt: Duration::from_millis(400),
    terminate: Duration::from_millis(400),
};

fn shell(script: &str) -> Command {
    use std::os::unix::process::CommandExt;
    let mut command = Command::new("/bin/sh");
    command
        .arg("-c")
        .arg(script)
        .stdin(std::process::Stdio::null())
        .process_group(0);
    // Tests run in the background (`cargo test &`) inherit SIGINT ignored, and a
    // shell can't trap a signal ignored when it started. The runtime handles it,
    // so what it starts has the default.
    unsafe {
        command.pre_exec(|| {
            libc::signal(libc::SIGINT, libc::SIG_DFL);
            Ok(())
        });
    }
    command
}

#[test]
fn a_timed_out_command_is_stopped_with_its_group() {
    // A background job of a script ignores SIGINT: SIGTERM ends it.
    let script = "sleep 600 & echo started $!; sleep 600";
    // A busy Mac may not have started the script by the first deadline.
    let (ran, background) = [300, 3_000, 30_000]
        .into_iter()
        .find_map(|deadline| {
            let ran = execute(
                shell(script),
                Duration::from_millis(deadline),
                &AtomicBool::new(false),
                QUICK,
            )
            .unwrap();
            let job = ran.output.trim().strip_prefix("started ")?.parse().ok()?;
            Some((ran, job))
        })
        .expect("the script never started");
    assert!(ran.timed_out && !ran.success());
    // Gone once launchd has reaped it.
    let end = Instant::now() + Duration::from_secs(30);
    while unsafe { libc::kill(background, 0) } == 0 {
        assert!(
            Instant::now() < end,
            "the background child wasn't stopped with the group"
        );
        std::thread::sleep(Duration::from_millis(10));
    }
    let ran = execute(
        shell("sleep 30"),
        Duration::from_secs(30),
        &AtomicBool::new(true),
        QUICK,
    )
    .unwrap();
    assert!(ran.cancelled && !ran.timed_out && !ran.success());
}

/// Runs `script`, stopped once it has made the file `ready`: its traps are set
/// by then, however loaded the machine is.
fn stopped_once_ready(script: &str, ready: &Path, stop: Stop) -> Ran {
    let cancel = AtomicBool::new(false);
    std::thread::scope(|scope| {
        scope.spawn(|| {
            let end = Instant::now() + Duration::from_secs(30);
            while !ready.exists() && Instant::now() < end {
                std::thread::sleep(Duration::from_millis(5));
            }
            cancel.store(true, Ordering::SeqCst);
        });
        execute(shell(script), Duration::from_secs(60), &cancel, stop).unwrap()
    })
}

#[test]
fn stopping_escalates_from_interrupt_to_terminate_to_kill() {
    let dir = tempfile::tempdir().unwrap();
    let log = dir.path().join("signals");
    let ready = dir.path().join("ready");
    // Ignores both: only SIGKILL ends it, after both graces.
    let script = format!(
        "trap 'echo INT >> \"{0}\"' INT; trap 'echo TERM >> \"{0}\"' TERM; : > \"{1}\"; while :; do sleep 0.05; done",
        log.display(),
        ready.display()
    );
    // A busy Mac may not run the traps within short graces: longer ones then.
    for grace in [400, 4_000, 20_000].map(Duration::from_millis) {
        let _ = std::fs::remove_file(&ready);
        let _ = std::fs::remove_file(&log);
        let stop = Stop {
            interrupt: grace,
            terminate: grace,
        };
        let started = Instant::now();
        let ran = stopped_once_ready(&script, &ready, stop);
        assert!(ran.cancelled);
        assert!(started.elapsed() >= grace * 2);
        if std::fs::read_to_string(&log).is_ok_and(|log| log == "INT\nTERM\n") {
            break;
        }
    }
    assert_eq!(std::fs::read_to_string(&log).unwrap(), "INT\nTERM\n");
    // A hook that cleans up on Ctrl-C (as pre-commit and lint-staged do)
    // finishes it, and nothing more is sent.
    std::fs::remove_file(&ready).unwrap();
    let restored = dir.path().join("restored");
    let script = format!(
        "trap 'sleep 0.2; echo restored > \"{}\"; exit 130' INT; trap 'echo TERM >> \"{}\"' TERM; : > \"{}\"; while :; do sleep 0.05; done",
        restored.display(),
        log.display(),
        ready.display()
    );
    let ran = stopped_once_ready(
        &script,
        &ready,
        Stop {
            interrupt: Duration::from_secs(20),
            terminate: Duration::from_secs(20),
        },
    );
    assert!(ran.cancelled);
    assert_eq!(std::fs::read_to_string(&restored).unwrap(), "restored\n");
    assert_eq!(
        std::fs::read_to_string(&log).unwrap(),
        "INT\nTERM\n",
        "no SIGTERM"
    );
}

#[test]
fn output_keeps_its_last_64_kib() {
    let ran = execute(
        shell("head -c 100000 /dev/zero | tr '\\0' a; printf END"),
        Duration::from_secs(60),
        &AtomicBool::new(false),
        QUICK,
    )
    .unwrap();
    assert!(ran.success() && ran.truncated);
    assert_eq!(ran.output.len(), OUTPUT_LIMIT);
    assert!(ran.output.ends_with("END"));
}

#[test]
fn redirecting_variables_never_reach_git() {
    let command = user_git(Path::new("/tmp"));
    let envs: BTreeMap<_, _> = command
        .get_envs()
        .map(|(k, v)| (k.to_os_string(), v.map(|v| v.to_os_string())))
        .collect();
    assert_eq!(
        envs.get(OsStr::new("GIT_TERMINAL_PROMPT")),
        Some(&Some("0".into()))
    );
    assert_eq!(
        envs.get(OsStr::new("GIT_EDITOR")),
        Some(&Some("true".into()))
    );
    for name in REDIRECTING {
        assert!(
            !matches!(envs.get(OsStr::new(name)), Some(Some(_))),
            "{name} reaches Git"
        );
    }
    assert_eq!(user_variable("GIT_DIR"), None);
}
