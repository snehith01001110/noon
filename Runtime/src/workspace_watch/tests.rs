use super::*;
use crate::watch_events;
use crate::watch_events::event::{AccessKind, CreateKind, DataChange, MetadataKind, RemoveKind};
use std::process::Command;

fn git(dir: &Path, args: &[&str]) {
    let status = Command::new(crate::platform::git())
        .args(args)
        .current_dir(dir)
        .env_remove("GIT_DIR")
        .status()
        .unwrap();
    assert!(status.success());
}

/// A repository with an ignored `build/`, `*.log`, and one tracked file.
fn repository() -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    git(&root, &["init", "-q"]);
    std::fs::write(root.join(".gitignore"), "build/\n*.log\n").unwrap();
    std::fs::write(root.join("README.md"), "hello\n").unwrap();
    git(&root, &["add", "-A"]);
    git(
        &root,
        &[
            "-c",
            "user.email=a@b",
            "-c",
            "user.name=t",
            "commit",
            "-qm",
            "x",
        ],
    );
    (dir, root)
}

fn event(kind: EventKind, root: &Path, paths: &[&str]) -> watch_events::Result<Event> {
    let mut event = Event::new(kind);
    for path in paths {
        event = event.add_path(root.join(path));
    }
    Ok(event)
}

fn write() -> EventKind {
    EventKind::Modify(ModifyKind::Data(DataChange::Content))
}

/// Polls until `until` holds for the observations so far, or `seconds` pass.
fn collect(
    watcher: &mut Watcher,
    seconds: u64,
    until: impl Fn(&[Metadata]) -> bool,
) -> Vec<Metadata> {
    let deadline = Instant::now() + Duration::from_secs(seconds);
    let mut out = vec![];
    while Instant::now() < deadline && !until(&out) {
        out.extend(watcher.poll());
        std::thread::sleep(Duration::from_millis(20));
    }
    out
}

fn edits(events: &[Metadata]) -> Vec<String> {
    files(events, WRITE)
}

fn removals(events: &[Metadata]) -> Vec<String> {
    files(events, REMOVE)
}

fn files(events: &[Metadata], value: &str) -> Vec<String> {
    events
        .iter()
        .filter(|e| e.kind == "edit" && e.value == value)
        .map(|e| {
            let raw = base64::Engine::decode(
                &base64::engine::general_purpose::STANDARD,
                e.file_id.as_ref().unwrap(),
            )
            .unwrap();
            String::from_utf8(raw).unwrap()
        })
        .collect()
}

#[test]
fn writes_coalesce_per_window_and_only_files_that_count_are_edits() {
    let (_dir, root) = repository();
    std::fs::create_dir_all(root.join("build")).unwrap();
    std::fs::create_dir_all(root.join("src")).unwrap();
    std::fs::create_dir_all(root.join("vendor/inner/.git")).unwrap();
    for file in ["src/a.rs", "build/out.o", "app.log", "vendor/inner/x.rs"] {
        std::fs::write(root.join(file), "x").unwrap();
    }
    std::os::unix::fs::symlink(root.join("README.md"), root.join("link.md")).unwrap();
    let common = root.join(".git");
    let mut watcher = Watcher::detached(&root, &common);
    let shared = Arc::clone(&watcher.shared);
    // Three writes to one file and the rest in one window.
    for _ in 0..3 {
        observe(&shared, &root, event(write(), &root, &["src/a.rs"]));
    }
    observe(
        &shared,
        &root,
        event(
            EventKind::Create(CreateKind::File),
            &root,
            &[
                "build/out.o",
                "app.log",
                "vendor/inner/x.rs",
                "link.md",
                "gone.txt",
                ".git/index",
            ],
        ),
    );
    observe(
        &shared,
        &root,
        event(EventKind::Access(AccessKind::Any), &root, &["README.md"]),
    );
    observe(
        &shared,
        &root,
        event(
            EventKind::Modify(ModifyKind::Metadata(MetadataKind::Any)),
            &root,
            &["README.md"],
        ),
    );
    observe(
        &shared,
        &root,
        event(EventKind::Remove(RemoveKind::File), &root, &["README.md"]),
    );
    let seen = collect(&mut watcher, 5, |e| !edits(e).is_empty());
    std::thread::sleep(Duration::from_millis(600));
    let seen: Vec<Metadata> = seen.into_iter().chain(watcher.poll()).collect();
    assert_eq!(seen[0].kind, "observer_state");
    assert_eq!(seen[0].value, "available");
    // A remove event for a file still there (replaced) is a write (SK2c).
    assert_eq!(edits(&seen), ["README.md", "src/a.rs"], "{seen:?}");
    // A path created then gone before it was ever reported written isn't a
    // removal (SK2c review: an atomic save's temporary file).
    assert!(removals(&seen).is_empty(), "{seen:?}");
    // A later write in a new window is a new edit.
    observe(
        &shared,
        &root,
        event(write(), &root, &["src/a.rs", "README.md"]),
    );
    let again = collect(&mut watcher, 5, |e| edits(e).len() >= 2);
    assert_eq!(edits(&again), ["README.md", "src/a.rs"]);
}

#[test]
fn the_rate_cap_reports_one_gap_per_episode_and_recovers() {
    let (_dir, root) = repository();
    let names: Vec<String> = (0..40).map(|i| format!("f{i:02}.txt")).collect();
    for name in &names {
        std::fs::write(root.join(name), "x").unwrap();
    }
    let mut watcher = Watcher::detached(&root, &root.join(".git"));
    let shared = Arc::clone(&watcher.shared);
    let refs: Vec<&str> = names.iter().map(String::as_str).collect();
    observe(&shared, &root, event(write(), &root, &refs));
    let seen = collect(&mut watcher, 5, |e| {
        e.iter().any(|m| m.kind == "observer_gap")
    });
    std::thread::sleep(Duration::from_millis(400));
    let seen: Vec<Metadata> = seen.into_iter().chain(watcher.poll()).collect();
    assert_eq!(edits(&seen).len(), RATE_LIMIT);
    assert_eq!(
        seen.iter()
            .filter(|m| m.kind == "observer_gap" && m.value == "tracking_limit")
            .count(),
        1
    );
    // After a full second under the cap, a single write arrives.
    std::thread::sleep(Duration::from_millis(1200));
    observe(&shared, &root, event(write(), &root, &["f00.txt"]));
    let later = collect(&mut watcher, 5, |e| !edits(e).is_empty());
    assert_eq!(edits(&later), ["f00.txt"]);
    assert!(!later.iter().any(|m| m.kind == "observer_gap"));
}

#[test]
fn a_second_burst_after_a_quiet_second_reports_its_own_gap() {
    let (_dir, root) = repository();
    let names: Vec<String> = (0..40).map(|i| format!("f{i:02}.txt")).collect();
    for name in &names {
        std::fs::write(root.join(name), "x").unwrap();
    }
    let mut watcher = Watcher::detached(&root, &root.join(".git"));
    let shared = Arc::clone(&watcher.shared);
    let refs: Vec<&str> = names.iter().map(String::as_str).collect();
    let gaps = |seen: &[Metadata]| {
        seen.iter()
            .filter(|m| m.kind == "observer_gap" && m.value == "tracking_limit")
            .count()
    };
    observe(&shared, &root, event(write(), &root, &refs));
    let first = collect(&mut watcher, 5, |e| gaps(e) == 1);
    assert_eq!(gaps(&first), 1, "{first:?}");
    // No batch in between: the quiet second alone ends the episode.
    std::thread::sleep(Duration::from_millis(1300));
    let quiet = watcher.poll();
    assert_eq!(gaps(&quiet), 0);
    observe(&shared, &root, event(write(), &root, &refs));
    let second = collect(&mut watcher, 5, |e| gaps(e) == 1);
    assert_eq!(gaps(&second), 1, "{second:?}");
    assert_eq!(edits(&second).len(), RATE_LIMIT);
}

#[test]
fn a_path_git_refuses_alone_never_drops_the_rest_of_its_batch() {
    let (_dir, root) = repository();
    let head = Command::new(crate::platform::git())
        .args(["rev-parse", "HEAD"])
        .current_dir(&root)
        .output()
        .unwrap();
    let head = String::from_utf8(head.stdout).unwrap();
    // A gitlink never checked out (an empty folder, as in a new workspace),
    // with no `.gitmodules` entry; and a stale `.gitmodules` entry naming a
    // tracked folder, which must hide nothing.
    git(
        &root,
        &[
            "update-index",
            "--add",
            "--cacheinfo",
            &format!("160000,{},emb", head.trim()),
        ],
    );
    std::fs::write(
        root.join(".gitmodules"),
        "[submodule \"src\"]\n\tpath = src\n",
    )
    .unwrap();
    std::fs::create_dir_all(root.join("emb")).unwrap();
    std::fs::create_dir_all(root.join("src")).unwrap();
    std::fs::create_dir_all(root.join("real")).unwrap();
    std::os::unix::fs::symlink(root.join("real"), root.join("linked")).unwrap();
    for file in ["emb/x.c", "src/a.rs", "real/b.rs", "new.txt"] {
        std::fs::write(root.join(file), "x").unwrap();
    }
    let mut watcher = Watcher::detached(&root, &root.join(".git"));
    let shared = Arc::clone(&watcher.shared);
    observe(
        &shared,
        &root,
        event(
            write(),
            &root,
            &["emb/x.c", "linked/b.rs", "src/a.rs", "new.txt"],
        ),
    );
    let seen = collect(&mut watcher, 5, |e| edits(e).len() >= 2);
    std::thread::sleep(Duration::from_millis(400));
    let seen: Vec<Metadata> = seen.into_iter().chain(watcher.poll()).collect();
    assert_eq!(edits(&seen), ["new.txt", "src/a.rs"], "{seen:?}");
    assert!(!seen.iter().any(|m| m.kind == "observer_gap"), "{seen:?}");
    // Answered once: the refused path is cached, not asked again.
    assert_eq!(shared.lock().cache.get(b"emb/x.c".as_slice()), Some(&true));
}

#[test]
fn pending_overflow_is_a_tracking_limit_and_errors_end_availability() {
    let (_dir, root) = repository();
    let mut watcher = Watcher::detached(&root, &root.join(".git"));
    let shared = Arc::clone(&watcher.shared);
    let names: Vec<String> = (0..MAX_PENDING + 5)
        .map(|i| format!("missing/{i}"))
        .collect();
    let refs: Vec<&str> = names.iter().map(String::as_str).collect();
    observe(&shared, &root, event(write(), &root, &refs));
    let seen = collect(&mut watcher, 5, |e| {
        e.iter().any(|m| m.kind == "observer_gap")
    });
    assert!(seen.iter().any(|m| m.value == "tracking_limit"), "{seen:?}");
    assert!(edits(&seen).is_empty(), "missing files have no identity");
    // A rescan flips availability around the next batch.
    observe(
        &shared,
        &root,
        Ok(Event::new(EventKind::Any).set_flag(watch_events::event::Flag::Rescan)),
    );
    let flipped = collect(&mut watcher, 5, |e| {
        e.iter().filter(|m| m.kind == "observer_state").count() >= 2
    });
    let states: Vec<&str> = flipped
        .iter()
        .filter(|m| m.kind == "observer_state")
        .map(|m| m.value.as_str())
        .collect();
    assert_eq!(states, ["unavailable", "available"]);
    // A watcher error: unavailable for good.
    observe(&shared, &root, Err(watch_events::Error::generic("boom")));
    let failed = collect(&mut watcher, 5, |e| {
        e.iter().any(|m| m.value == "unavailable")
    });
    assert!(failed
        .iter()
        .any(|m| m.kind == "observer_state" && m.value == "unavailable"));
    std::fs::write(root.join("README.md"), "later").unwrap();
    observe(&shared, &root, event(write(), &root, &["README.md"]));
    std::thread::sleep(Duration::from_millis(600));
    assert!(edits(&watcher.poll()).is_empty(), "nothing after a failure");
}

#[test]
fn a_failed_classification_drops_its_batch_once_noted() {
    let (_dir, root) = repository();
    std::fs::write(root.join("new.txt"), "x").unwrap();
    // The wrong common directory: check-ignore's identity check fails.
    let other = tempfile::tempdir().unwrap();
    let mut watcher = Watcher::detached(&root, other.path());
    let shared = Arc::clone(&watcher.shared);
    observe(&shared, &root, event(write(), &root, &["new.txt"]));
    let seen = collect(&mut watcher, 5, |e| {
        e.iter().any(|m| m.kind == "observer_gap")
    });
    assert!(seen.iter().any(|m| m.value == "queue_pressure"), "{seen:?}");
    assert!(edits(&seen).is_empty());
}

#[test]
fn stopping_never_waits_for_the_worker() {
    let (_dir, root) = repository();
    let watcher = Watcher::detached(&root, &root.join(".git"));
    let shared = Arc::clone(&watcher.shared);
    observe(&shared, &root, event(write(), &root, &["README.md"]));
    let started = Instant::now();
    drop(watcher);
    assert!(started.elapsed() < Duration::from_millis(100));
}

#[test]
fn an_announced_save_is_not_an_edit_once_and_temporary_files_never_are() {
    let (_dir, root) = repository();
    std::fs::write(root.join(".noon-write-0123"), "x").unwrap();
    let mut watcher = Watcher::detached(&root, &root.join(".git"));
    let shared = Arc::clone(&watcher.shared);
    let readme = base64::Engine::encode(&base64::engine::general_purpose::STANDARD, b"README.md");
    watcher.expect_own_write(readme.clone(), Instant::now() + Duration::from_secs(5));
    // An expired announcement is forgotten.
    watcher.expect_own_write("eA==".into(), Instant::now());
    observe(
        &shared,
        &root,
        event(write(), &root, &["README.md", ".noon-write-0123"]),
    );
    std::thread::sleep(Duration::from_millis(600));
    let first: Vec<Metadata> = collect(&mut watcher, 1, |_| false);
    assert!(edits(&first).is_empty(), "{first:?}");
    assert!(watcher.own_writes.is_empty());
    // The next write is counted again.
    observe(&shared, &root, event(write(), &root, &["README.md"]));
    let again = collect(&mut watcher, 5, |e| !edits(e).is_empty());
    assert_eq!(edits(&again), ["README.md"]);
    // Bounded.
    for index in 0..100 {
        watcher.expect_own_write(format!("{index}"), Instant::now() + Duration::from_secs(5));
    }
    assert_eq!(watcher.own_writes.len(), MAX_OWN_WRITES);
}

#[test]
fn os_and_editor_clutter_is_never_an_edit() {
    // P0.7: Finder's and editors' files move no agent and show no one Working.
    let (_dir, root) = repository();
    let clutter = [
        ".DS_Store",
        ".README.md.swp",
        "README.md~",
        "._README.md",
        "UserInterfaceState.xcuserstate.sb-f731e2ea-a1B2c3",
    ];
    for name in clutter {
        std::fs::write(root.join(name), "x").unwrap();
    }
    let mut watcher = Watcher::detached(&root, &root.join(".git"));
    let shared = Arc::clone(&watcher.shared);
    observe(&shared, &root, event(write(), &root, &clutter));
    std::thread::sleep(Duration::from_millis(600));
    let quiet: Vec<Metadata> = collect(&mut watcher, 1, |_| false);
    assert!(edits(&quiet).is_empty(), "{quiet:?}");
    observe(&shared, &root, event(write(), &root, &["README.md"]));
    let real = collect(&mut watcher, 5, |e| !edits(e).is_empty());
    assert_eq!(edits(&real), ["README.md"]);
}

#[test]
fn a_file_deleted_or_renamed_away_is_a_removal() {
    // SK2c: a file created and deleted between two Git status samples
    // must leave its task's overlay. Only paths reported written count.
    let (_dir, root) = repository();
    std::fs::create_dir_all(root.join("src")).unwrap();
    for file in ["src/kept.rs", "src/old.rs", "src/moved.rs"] {
        std::fs::write(root.join(file), "x").unwrap();
    }
    let mut watcher = Watcher::detached(&root, &root.join(".git"));
    let shared = Arc::clone(&watcher.shared);
    observe(
        &shared,
        &root,
        event(write(), &root, &["src/old.rs", "src/moved.rs"]),
    );
    let seen = collect(&mut watcher, 5, |e| edits(e).len() >= 2);
    assert_eq!(edits(&seen), ["src/moved.rs", "src/old.rs"], "{seen:?}");
    for file in ["src/kept.rs", "src/old.rs", "src/moved.rs"] {
        std::fs::remove_file(root.join(file)).unwrap();
    }
    // `kept.rs` was never reported written: Git status's to report.
    observe(
        &shared,
        &root,
        event(
            EventKind::Remove(RemoveKind::File),
            &root,
            &["src/old.rs", "src/kept.rs"],
        ),
    );
    observe(
        &shared,
        &root,
        event(
            EventKind::Modify(ModifyKind::Name(watch_events::event::RenameMode::From)),
            &root,
            &["src/moved.rs"],
        ),
    );
    observe(
        &shared,
        &root,
        event(EventKind::Remove(RemoveKind::File), &root, &[".git/index"]),
    );
    let seen = collect(&mut watcher, 5, |e| removals(e).len() >= 2);
    assert_eq!(removals(&seen), ["src/moved.rs", "src/old.rs"], "{seen:?}");
    assert!(edits(&seen).is_empty(), "{seen:?}");
    assert!(valid("edit", REMOVE) && valid("edit", WRITE) && !valid("edit", "delete"));
}

#[test]
fn an_atomic_save_s_temporary_file_is_never_a_removal() {
    // SK2c review: a save written beside its target and renamed over it
    // is one write, no removal (and so no share of the rate cap).
    let (_dir, root) = repository();
    std::fs::create_dir_all(root.join("src")).unwrap();
    std::fs::write(root.join("src/x.rs"), "new").unwrap();
    let mut watcher = Watcher::detached(&root, &root.join(".git"));
    let shared = Arc::clone(&watcher.shared);
    observe(
        &shared,
        &root,
        event(
            EventKind::Create(CreateKind::File),
            &root,
            &["src/.x.rs.tmp.123"],
        ),
    );
    observe(
        &shared,
        &root,
        event(
            EventKind::Modify(ModifyKind::Name(watch_events::event::RenameMode::From)),
            &root,
            &["src/.x.rs.tmp.123"],
        ),
    );
    observe(
        &shared,
        &root,
        event(
            EventKind::Modify(ModifyKind::Name(watch_events::event::RenameMode::To)),
            &root,
            &["src/x.rs"],
        ),
    );
    let seen = collect(&mut watcher, 5, |e| !edits(e).is_empty());
    std::thread::sleep(Duration::from_millis(600));
    let seen: Vec<Metadata> = seen.into_iter().chain(watcher.poll()).collect();
    assert_eq!(edits(&seen), ["src/x.rs"], "{seen:?}");
    assert!(removals(&seen).is_empty(), "{seen:?}");
}

#[test]
fn the_vocabulary_is_closed() {
    assert!(valid("edit", "write") && !valid("edit", "read"));
    assert!(valid("observer_state", "available") && valid("observer_state", "unavailable"));
    assert!(valid("observer_gap", "tracking_limit") && valid("observer_gap", "queue_pressure"));
    assert!(
        !valid("observer_gap", "packet_limit")
            && !valid("read", "write")
            && !valid("search", "write")
    );
}

#[test]
fn a_dropped_watcher_ends_a_git_blocked_on_its_config() {
    use std::os::unix::fs::OpenOptionsExt;
    let (_dir, root) = repository();
    let watcher = Watcher::detached(&root, &root.join(".git"));
    let config = root.join(".git/config");
    std::fs::remove_file(&config).unwrap();
    let name = std::ffi::CString::new(config.as_os_str().as_bytes()).unwrap();
    assert_eq!(unsafe { libc::mkfifo(name.as_ptr(), 0o600) }, 0);
    // A FIFO opens for writing without waiting only while someone reads it.
    let reader = || {
        std::fs::OpenOptions::new()
            .write(true)
            .custom_flags(libc::O_NONBLOCK)
            .open(&config)
    };
    std::fs::write(root.join("a.txt"), "x").unwrap();
    observe(&watcher.shared, &root, event(write(), &root, &["a.txt"]));
    let end = Instant::now() + Duration::from_secs(20);
    // Held open, so the Git reading it stays blocked.
    let held = loop {
        match reader() {
            Ok(held) => break held,
            Err(_) => assert!(Instant::now() < end, "no Git read the config"),
        }
        std::thread::sleep(Duration::from_millis(1));
    };
    drop(watcher);
    let left = reader();
    assert_eq!(
        left.err().and_then(|e| e.raw_os_error()),
        Some(libc::ENXIO),
        "Git still reads the config"
    );
    drop(held);
}
