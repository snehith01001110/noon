use super::*;
use std::time::Instant;

fn text(page: &Value) -> String {
    page["chunks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|chunk| {
            String::from_utf8_lossy(&STANDARD.decode(chunk["data"].as_str().unwrap()).unwrap())
                .into_owned()
        })
        .collect()
}

#[test]
fn pages_are_in_order_and_keep_the_newest_output() {
    let mut output = Output::default();
    for index in 0..10 {
        output.push(format!("{index}").as_bytes());
    }
    let page = output.page(4);
    assert_eq!(text(&page), "456789");
    assert_eq!(
        (page["first_available"].clone(), page["truncated"].clone()),
        (json!(1), json!(false))
    );
    assert_eq!(
        (page["ended"].clone(), page["more"].clone()),
        (json!(false), json!(false))
    );
    // Past the bytes kept, the oldest go and a reader behind them is told.
    output.push(&vec![b'x'; RETENTION]);
    let page = output.page(0);
    assert_eq!(page["truncated"], true);
    assert_eq!(page["first_available"], 11);
    // An echo is a chunk of a few bytes: their number is bounded too.
    let mut echoes = Output::default();
    for _ in 0..RETENTION_CHUNKS + 10 {
        echoes.push(b"k");
    }
    assert_eq!(echoes.chunks.len(), RETENTION_CHUNKS);
    let first = echoes.page(0);
    assert_eq!(
        (
            first["more"].clone(),
            first["chunks"].as_array().unwrap().len()
        ),
        (json!(true), PAGE_CHUNKS)
    );
    echoes.exit = Some(Some(3));
    assert_eq!(
        (
            echoes.page(0)["ended"].clone(),
            echoes.page(0)["exit_code"].clone()
        ),
        (json!(true), json!(3))
    );
    echoes.exit = Some(None);
    assert_eq!(echoes.page(0)["exit_code"], Value::Null);
}

#[test]
fn noon_own_variables_never_reach_a_terminal() {
    assert!(internal("ATLAS_SESSION_ID") && internal("NOON_X") && internal("GIT_TRACE2_EVENT"));
    assert!(!internal("PATH") && !internal("GIT_EDITOR") && !internal("HOME"));
    let environment = environment();
    assert!(environment.iter().all(|(name, _)| !internal(name)));
    assert!(environment.contains(&("TERM".to_owned(), "xterm-256color".to_owned())));
    assert_eq!(
        environment
            .iter()
            .filter(|(name, _)| name == "TERM")
            .count(),
        1
    );
}

fn shells() -> (Shells, Arc<Mutex<Vec<String>>>) {
    let told = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&told);
    (
        Shells::new(move |id| seen.lock().unwrap().push(id.to_owned())),
        told,
    )
}

fn place(folder: &Path) -> Place {
    Place {
        root: json!({"project": "p"}),
        folder: folder.to_path_buf(),
    }
}

/// Waits until `id`'s output (from the start) holds `wanted`, or it ends.
fn wait_for(shells: &Shells, id: &str, wanted: &str) -> String {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        let page = shells.page(id, 0).unwrap();
        let all = text(&page);
        if all.contains(wanted) || Instant::now() > deadline {
            return all;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn ended(shells: &Shells, id: &str) -> Value {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        let page = shells.page(id, 0).unwrap();
        if page["ended"] == true || Instant::now() > deadline {
            return page;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn a_terminal_runs_in_its_folder_takes_input_and_reports_its_exit() {
    let folder = tempfile::tempdir().unwrap();
    let folder = folder.path().canonicalize().unwrap();
    let (mut shells, told) = shells();
    let opened = shells
        .start("t1", place(&folder), 100, 30, Path::new("/bin/sh"), &[])
        .unwrap();
    assert_eq!(
        (opened["id"].clone(), opened["ended"].clone()),
        (json!("t1"), json!(false))
    );
    assert_eq!(opened["folder"], folder.to_string_lossy().as_ref());
    shells
        .input(
            "t1",
            b"pwd; echo \"cols=$(tput cols 2>/dev/null || stty size)\"; echo \"term=$TERM\"\n"
                .to_vec(),
        )
        .unwrap();
    // The typed line's echo holds "term=$TERM": wait for the value.
    let shown = wait_for(&shells, "t1", "term=xterm-256color");
    assert!(shown.contains(folder.to_string_lossy().as_ref()), "{shown}");
    assert!(shown.contains("term=xterm-256color"), "{shown}");
    // A resize reaches the shell.
    shells.resize("t1", 132, 40).unwrap();
    shells.input("t1", b"stty size\n".to_vec()).unwrap();
    assert!(wait_for(&shells, "t1", "40 132").contains("40 132"));
    shells.input("t1", b"exit 3\n".to_vec()).unwrap();
    let page = ended(&shells, "t1");
    assert_eq!(
        (page["ended"].clone(), page["exit_code"].clone()),
        (json!(true), json!(3))
    );
    assert!(shells.ready("t1", i64::MAX));
    assert!(!told.lock().unwrap().is_empty());
    assert!(shells.input("t1", b"x".to_vec()).is_err());
    assert_eq!(shells.running(), 0);
    assert_eq!(shells.list().len(), 1);
    shells.close("t1").unwrap();
    assert!(shells.list().is_empty() && shells.page("t1", 0).is_err());
}

#[test]
fn closing_hangs_up_the_shell_and_what_it_runs_in_front() {
    let folder = tempfile::tempdir().unwrap();
    let (mut shells, _) = shells();
    let opened = shells
        .start(
            "t2",
            place(folder.path()),
            80,
            24,
            Path::new("/bin/sh"),
            &[],
        )
        .unwrap();
    let shell_pid = opened["pid"].as_i64().unwrap() as i32;
    shells
        .input("t2", b"echo started; exec 2>&1; sleep 300\n".to_vec())
        .unwrap();
    wait_for(&shells, "t2", "started");
    std::thread::sleep(Duration::from_millis(200));
    let front = shells.shells["t2"]
        .master
        .lock()
        .unwrap()
        .process_group_leader()
        .unwrap();
    assert_ne!(front, shell_pid, "sleep should run in front");
    shells.close("t2").unwrap();
    let gone = |pid: i32| unsafe { libc::kill(pid, 0) } != 0;
    let deadline = Instant::now() + CLOSE_GRACE + Duration::from_secs(3);
    while !(gone(shell_pid) && gone(front)) && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(50));
    }
    assert!(gone(shell_pid), "the shell outlived its close");
    assert!(gone(front), "what ran in front outlived the close");
}

#[test]
fn ids_folders_and_duplicates_are_checked() {
    let folder = tempfile::tempdir().unwrap();
    let (mut shells, _) = shells();
    for id in ["", "a b", "../x", &"x".repeat(129)] {
        assert!(
            shells
                .start(id, place(folder.path()), 80, 24, Path::new("/bin/sh"), &[])
                .is_err(),
            "{id:?}"
        );
    }
    let missing = folder.path().join("missing");
    assert!(shells
        .start("t3", place(&missing), 80, 24, Path::new("/bin/sh"), &[])
        .is_err());
    shells
        .start(
            "t3",
            place(folder.path()),
            80,
            24,
            Path::new("/bin/sh"),
            &[],
        )
        .unwrap();
    assert!(shells
        .start(
            "t3",
            place(folder.path()),
            80,
            24,
            Path::new("/bin/sh"),
            &[]
        )
        .is_err());
    // A program that can't start is an error, not a terminal.
    assert!(shells
        .start(
            "t4",
            place(folder.path()),
            80,
            24,
            Path::new("/nonexistent/shell"),
            &[]
        )
        .is_err());
    assert!(shells.page("t4", 0).is_err());
    shells.close_all(Duration::from_millis(500));
    assert!(shells.list().is_empty());
    let link = folder.path().join("link");
    std::os::unix::fs::symlink(folder.path(), &link).unwrap();
    assert!(!usable_folder(&link) && usable_folder(folder.path()));
}

#[test]
fn a_running_terminal_is_open_in_its_folder_and_those_above_it() {
    let folder = tempfile::tempdir().unwrap();
    let inner = folder.path().join("inner");
    std::fs::create_dir(&inner).unwrap();
    let (mut shells, _) = shells();
    shells
        .start("t5", place(&inner), 80, 24, Path::new("/bin/sh"), &[])
        .unwrap();
    assert!(shells.open_in(&inner) && shells.open_in(folder.path()));
    assert!(
        !shells.open_in(&folder.path().join("other"))
            && !shells.open_in(&folder.path().join("inn"))
    );
    shells.input("t5", b"exit\n".to_vec()).unwrap();
    ended(&shells, "t5");
    assert!(
        !shells.open_in(folder.path()),
        "an ended shell holds nothing"
    );
}

#[test]
fn a_closed_terminal_is_let_go_while_a_detached_job_still_holds_its_pty() {
    let folder = tempfile::tempdir().unwrap();
    let (mut shells, _) = shells();
    shells
        .start(
            "t6",
            place(folder.path()),
            80,
            24,
            Path::new("/bin/sh"),
            &[],
        )
        .unwrap();
    // A job that ignores the hang-up and keeps the PTY as its input.
    shells
        .input(
            "t6",
            b"nohup sleep 30 >/dev/null 2>&1 & echo jo''b:$!\n".to_vec(),
        )
        .unwrap();
    let shown = wait_for(&shells, "t6", "job:");
    assert!(shown.contains("job:"), "no job id: {shown:?}");
    let job: i32 = shown
        .split("job:")
        .last()
        .unwrap()
        .split_whitespace()
        .next()
        .unwrap()
        .parse()
        .unwrap();
    let held = Arc::clone(&shells.shells["t6"]);
    shells.close("t6").unwrap();
    let deadline = Instant::now() + CLOSE_GRACE + Duration::from_secs(3);
    while Arc::strong_count(&held) > 1 && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(50));
    }
    let count = Arc::strong_count(&held);
    unsafe { libc::kill(job, libc::SIGKILL) };
    assert!(held.ended(), "the shell outlived its close");
    assert_eq!(
        count, 1,
        "the terminal's threads still hold it while a job keeps its PTY"
    );
}

/// Starts a shell running, in front, a program that ignores the hang-up, and
/// returns that program's process id.
fn stubborn(shells: &mut Shells, id: &str, folder: &Path) -> i32 {
    shells
        .start(id, place(folder), 80, 24, Path::new("/bin/sh"), &[])
        .unwrap();
    shells
        .input(
            id,
            b"echo st''art:$$; exec /bin/sh -c 'trap \"\" HUP; echo pi''d:$$; exec sleep 300'\n"
                .to_vec(),
        )
        .unwrap();
    let shown = wait_for(shells, id, "pid:");
    shown
        .split("pid:")
        .last()
        .unwrap()
        .split_whitespace()
        .next()
        .unwrap()
        .parse()
        .unwrap()
}

fn gone_within(pid: i32, limit: Duration) -> bool {
    let deadline = Instant::now() + limit;
    while unsafe { libc::kill(pid, 0) } == 0 && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(20));
    }
    (unsafe { libc::kill(pid, 0) }) != 0
}

#[test]
fn a_program_that_ignores_the_hang_up_is_killed_after_the_grace_period() {
    let folder = tempfile::tempdir().unwrap();
    let (mut shells, _) = shells();
    let program = stubborn(&mut shells, "t7", folder.path());
    shells.close("t7").unwrap();
    std::thread::sleep(Duration::from_millis(500));
    assert!(
        unsafe { libc::kill(program, 0) } == 0,
        "it ignores SIGHUP, so it runs through the grace period"
    );
    assert!(
        gone_within(program, CLOSE_GRACE + Duration::from_secs(2)),
        "it outlived the close"
    );
}

#[test]
fn shutdown_kills_what_ignores_the_hang_up_before_it_returns() {
    let folder = tempfile::tempdir().unwrap();
    let (mut shells, _) = shells();
    let program = stubborn(&mut shells, "t8", folder.path());
    let started = Instant::now();
    shells.close_all(Duration::from_millis(300));
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "shutdown waited {:?}",
        started.elapsed()
    );
    assert!(
        gone_within(program, Duration::from_secs(1)),
        "it outlived the shutdown"
    );
}
