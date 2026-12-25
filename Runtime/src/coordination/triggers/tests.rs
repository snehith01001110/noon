use super::*;

fn id(path: &str) -> String {
    base64::Engine::encode(&base64::engine::general_purpose::STANDARD, path)
}

fn started(now: Instant) -> LiveSet {
    let mut live = LiveSet {
        folders: Some(|_| true),
        ..Default::default()
    };
    live.start("s", "p", PathBuf::from("/w/s"), now, 1);
    live
}

#[test]
fn a_started_task_is_listed_once_it_settles() {
    let t = Instant::now();
    let mut live = started(t);
    assert!(
        live.due(t + Duration::from_millis(1_500)).is_empty(),
        "not before it settles"
    );
    let [delta] = <[Delta; 1]>::try_from(live.due(t + SETTLE)).unwrap();
    assert!(
        delta.relist && delta.paths.is_empty() && delta.worktree == std::path::Path::new("/w/s")
    );
    assert!(
        live.due(t + Duration::from_secs(10)).is_empty(),
        "nothing more"
    );
}

#[test]
fn edits_wait_for_a_quiet_second_or_three_seconds_and_one_is_in_flight() {
    let t = Instant::now();
    let mut live = started(t);
    live.due(t + SETTLE);
    live.done("s", Finished::Done, t + SETTLE, 2);
    let t = t + Duration::from_secs(5);
    live.observe(
        "s",
        "workspace_watch",
        "edit",
        "write",
        Some(&id("a.ts")),
        t,
        10,
    );
    assert!(
        live.due(t + Duration::from_millis(900)).is_empty(),
        "a second of quiet first"
    );
    // A steady stream: due 3 s after the first change, whatever follows.
    for k in 1..=5 {
        live.observe(
            "s",
            "workspace_watch",
            "edit",
            "write",
            Some(&id(&format!("f{k}.ts"))),
            t + Duration::from_millis(500 * k),
            10,
        );
    }
    assert!(live.due(t + Duration::from_millis(2_900)).is_empty());
    let [delta] = <[Delta; 1]>::try_from(live.due(t + LATENCY)).unwrap();
    assert_eq!(delta.paths.len(), 6);
    assert!(!delta.relist && delta.observed_at == 10);
    // In flight: a newer change waits for it.
    live.observe(
        "s",
        "git_status",
        "file_state",
        "D.",
        Some(&id("gone.ts")),
        t + Duration::from_secs(4),
        20,
    );
    assert!(
        live.due(t + Duration::from_secs(9)).is_empty(),
        "one in flight"
    );
    live.done("s", Finished::Done, t + Duration::from_secs(9), 30);
    let [next] = <[Delta; 1]>::try_from(live.due(t + Duration::from_secs(9))).unwrap();
    assert_eq!(next.paths, [b"gone.ts".to_vec()]);
}

#[test]
fn gaps_operations_and_lost_deltas_list_the_worktree_again() {
    let t = Instant::now();
    let mut live = started(t);
    live.due(t + SETTLE);
    live.done("s", Finished::Done, t + SETTLE, 2);
    let t = t + Duration::from_secs(5);
    live.observe(
        "s",
        "workspace_watch",
        "observer_gap",
        "tracking_limit",
        None,
        t,
        1,
    );
    assert!(live.due(t + QUIET)[0].relist);
    live.done("s", Finished::Done, t + QUIET, 1);
    let t = t + Duration::from_secs(5);
    live.observe(
        "s",
        "git_trace2",
        "git_operation",
        "checkout:started",
        None,
        t,
        1,
    );
    assert!(
        live.due(t + Duration::from_secs(5)).is_empty(),
        "a started operation is nothing yet"
    );
    // SK2a review: a commit lists at the task's pace (below), not at once.
    live.observe(
        "s",
        "git_trace2",
        "git_operation",
        "commit:finished",
        None,
        t,
        1,
    );
    assert!(live.due(t + QUIET).is_empty(), "a commit waits its pace");
    live.observe(
        "s",
        "git_trace2",
        "git_operation",
        "checkout:finished",
        None,
        t,
        1,
    );
    assert!(live.due(t + QUIET)[0].relist);
    // The child ended with it: listed again.
    live.done("s", Finished::Lost, t + QUIET, 1);
    assert!(live.due(t + QUIET + QUIET)[0].relist);
}

fn commit(live: &mut LiveSet, now: Instant) {
    live.observe(
        "s",
        "git_trace2",
        "git_operation",
        "commit:finished",
        None,
        now,
        1,
    );
}

#[test]
fn a_commit_lists_the_task_once_at_its_pace() {
    // SK2a review: what differs from the base is the same, but a commit is
    // when an overlay was set right (a file created and deleted between two
    // samples): it is listed once its pace has passed since the last.
    let t = Instant::now();
    let mut live = started(t);
    live.due(t + SETTLE);
    live.done("s", Finished::Done, t + SETTLE, 2);
    commit(&mut live, t + SETTLE);
    commit(&mut live, t + SETTLE + QUIET);
    assert!(
        live.due(t + SETTLE + Duration::from_secs(9)).is_empty(),
        "not within ten seconds of the last listing"
    );
    let [delta] = <[Delta; 1]>::try_from(live.due(t + SETTLE + BLIND)).unwrap();
    assert!(delta.relist && delta.observed_at > 0);
    live.done("s", Finished::Done, t + SETTLE + BLIND, 3);
    assert!(
        live.due(t + Duration::from_secs(60)).is_empty(),
        "two commits, one listing"
    );
    // A commit long after the last listing lists at once (after its quiet).
    let later = t + Duration::from_secs(100);
    commit(&mut live, later);
    assert!(live.due(later)[0].relist);
}

#[test]
fn a_listing_that_failed_is_tried_again_at_its_pace() {
    // SK2a review: the overlay stays `tracking_limited` (its forecast
    // unavailable) until a listing works.
    let t = Instant::now();
    let mut live = started(t);
    live.due(t + SETTLE);
    live.done(
        "s",
        Finished::Unlisted,
        t + SETTLE + Duration::from_secs(5),
        2,
    );
    let t = t + SETTLE;
    assert!(
        live.due(t + Duration::from_secs(19)).is_empty(),
        "4 × its 5 s cost from its order"
    );
    assert!(live.due(t + Duration::from_secs(21))[0].relist);
    live.done("s", Finished::Done, t + Duration::from_secs(22), 3);
    assert!(
        live.due(t + Duration::from_secs(200)).is_empty(),
        "listed: no more"
    );
}

#[test]
fn a_listing_that_keeps_failing_is_tried_ever_less_often() {
    let t = Instant::now();
    let mut live = started(t);
    let mut at = t + SETTLE;
    let mut waits = Vec::new();
    for _ in 0..8 {
        let mut now = at;
        while live.due(now).is_empty() {
            now += Duration::from_secs(1);
        }
        waits.push((now - at).as_secs());
        // Ten seconds each: Git's time running out.
        at = now;
        live.done("s", Finished::Unlisted, now + Duration::from_secs(10), 2);
    }
    assert_eq!(waits, [0, 40, 40, 80, 160, 300, 300, 300]);
    // A commit doesn't wait that long, and one that works ends it.
    commit(&mut live, at + Duration::from_secs(20));
    let next = at + Duration::from_secs(40);
    assert!(live.due(next)[0].relist);
    live.done("s", Finished::Done, next, 3);
    assert!(live.due(next + Duration::from_secs(600)).is_empty());
}

#[test]
fn only_a_listing_says_how_long_the_next_waits() {
    let edit = |live: &mut LiveSet, now: Instant| {
        live.written("s", "YS5qcw==", now, 1);
        let [delta] = <[Delta; 1]>::try_from(live.due(now + QUIET)).unwrap();
        assert!(!delta.relist);
        now + QUIET
    };
    // An edit that asks Git nothing, after three listings failed: the wait stays.
    let t = Instant::now();
    let mut live = started(t);
    let mut at = t + SETTLE;
    for wait in [0, 10, 10] {
        at += Duration::from_secs(wait);
        assert!(live.due(at)[0].relist);
        live.done("s", Finished::Unlisted, at, 2);
    }
    let now = edit(&mut live, at + Duration::from_secs(1));
    live.done("s", Finished::Done, now, 3);
    assert!(live.due(at + Duration::from_secs(19)).is_empty());
    assert!(live.due(at + Duration::from_secs(20))[0].relist);
    // Several new files Git couldn't check, one after another: no longer a wait.
    let mut live = started(t);
    live.due(t + SETTLE);
    live.done("s", Finished::Done, t + SETTLE, 2);
    for second in 1..6 {
        let now = edit(&mut live, t + SETTLE + QUIET * second);
        live.done("s", Finished::Unlisted, now, 3);
    }
    assert!(live.due(t + SETTLE + BLIND)[0].relist);
}

#[test]
fn a_watcher_that_lost_events_lists_the_task() {
    // SK2a review: edits lost in a watcher's rescan, or while it is
    // unavailable, go unseen by the sampler when the file was already
    // changed: listed at once, then at its pace until it sees again.
    let t = Instant::now();
    let mut live = started(t);
    live.due(t + SETTLE);
    live.done("s", Finished::Done, t + SETTLE, 2);
    let t = t + SETTLE + Duration::from_secs(30);
    let watch = |live: &mut LiveSet, value: &str, now: Instant| {
        live.observe(
            "s",
            "workspace_watch",
            "observer_state",
            value,
            None,
            now,
            1,
        )
    };
    watch(&mut live, "unavailable", t);
    assert!(live.due(t + QUIET)[0].relist, "at once");
    live.done("s", Finished::Done, t + QUIET, 1);
    assert!(live.due(t + Duration::from_secs(5)).is_empty());
    assert!(live.due(t + QUIET + BLIND)[0].relist, "again at its pace");
    live.done("s", Finished::Done, t + QUIET + BLIND, 1);
    watch(&mut live, "available", t + Duration::from_secs(12));
    assert!(
        live.due(t + Duration::from_secs(100)).is_empty(),
        "seeing again: no more"
    );
}

#[test]
fn a_tasks_pace_is_at_most_a_minute() {
    // SK2a review: one very slow listing (a base build's setup ahead of
    // it) doesn't leave a blind task unlisted for minutes.
    let t = Instant::now();
    let mut live = started(t);
    live.due(t + SETTLE);
    live.observe(
        "s",
        "git_status",
        "observer_state",
        "unavailable",
        None,
        t + SETTLE,
        2,
    );
    live.done("s", Finished::Done, t + SETTLE + Duration::from_secs(40), 2);
    let t = t + SETTLE;
    assert!(live.due(t + Duration::from_secs(59)).is_empty());
    assert!(
        live.due(t + Duration::from_secs(61))[0].relist,
        "60 s, not 4 × 40 s"
    );
}

#[test]
fn a_blind_tasks_relists_back_off_with_their_cost() {
    // SK2a: a relist that took 10 s from its order to its end (a large
    // worktree, an indexer behind) waits 4 × 10 s before the next.
    let t = Instant::now();
    let mut live = started(t);
    live.due(t + SETTLE);
    live.done("s", Finished::Done, t + SETTLE, 2);
    live.observe(
        "s",
        "git_status",
        "observer_state",
        "unavailable",
        None,
        t + SETTLE,
        2,
    );
    let t = t + SETTLE + BLIND;
    let [first] = <[Delta; 1]>::try_from(live.due(t)).unwrap();
    assert!(first.relist);
    live.done("s", Finished::Done, t + Duration::from_secs(10), 3);
    assert!(
        live.due(t + Duration::from_secs(20)).is_empty(),
        "not after 10 s"
    );
    assert!(
        live.due(t + Duration::from_secs(39)).is_empty(),
        "nor before 4 × 10 s from its order"
    );
    assert!(live.due(t + Duration::from_secs(41))[0].relist);
}

#[test]
fn large_bursts_go_in_slices_and_sessions_take_turns() {
    let t = Instant::now();
    let mut live = started(t);
    live.start("r", "p", PathBuf::from("/w/r"), t, 1);
    for s in ["s", "r"] {
        live.due(t + SETTLE);
        live.done(s, Finished::Done, t + SETTLE, 2);
    }
    let t = t + Duration::from_secs(5);
    for k in 0..100 {
        live.observe(
            "s",
            "workspace_watch",
            "edit",
            "write",
            Some(&id(&format!("f{k:03}"))),
            t,
            1,
        );
    }
    live.observe(
        "r",
        "workspace_watch",
        "edit",
        "write",
        Some(&id("x")),
        t + Duration::from_millis(10),
        1,
    );
    let deltas = live.due(t + QUIET + Duration::from_millis(10));
    assert_eq!(
        deltas
            .iter()
            .map(|d| (d.session.as_str(), d.paths.len()))
            .collect::<Vec<_>>(),
        [("s", MAX_PATHS), ("r", 1)]
    );
    live.done("s", Finished::Done, t + Duration::from_secs(2), 1);
    let rest = live.due(t + Duration::from_secs(2));
    assert_eq!(rest.len(), 1);
    assert_eq!(rest[0].paths.len(), 100 - MAX_PATHS);
}

#[test]
fn ended_tasks_hear_only_the_user_and_base_changes_and_deleted_ones_nothing() {
    let t = Instant::now();
    let mut live = started(t);
    live.due(t + SETTLE);
    live.done("s", Finished::Done, t + SETTLE, 2);
    live.stop("s");
    // LM5a: its overlay is told, once, that it no longer runs.
    let told = live.due(t + Duration::from_secs(4));
    assert!(told.len() == 1 && !told[0].live && told[0].paths.is_empty() && !told[0].relist);
    live.done("s", Finished::Done, t + Duration::from_secs(4), 1);
    let t = t + Duration::from_secs(5);
    live.observe(
        "s",
        "workspace_watch",
        "edit",
        "write",
        Some(&id("a")),
        t,
        1,
    );
    assert!(
        live.due(t + Duration::from_secs(5)).is_empty(),
        "an ended task's watcher doesn't reach it"
    );
    live.written("s", &id("saved.md"), t, 1);
    assert_eq!(live.due(t + QUIET)[0].paths, [b"saved.md".to_vec()]);
    live.done("s", Finished::Done, t + QUIET, 1);
    live.base_changed("p", t + Duration::from_secs(2), 1);
    live.base_changed("other", t + Duration::from_secs(2), 1);
    assert!(live.due(t + Duration::from_secs(3))[0].relist);
    assert_eq!(live.drop_session("s"), Some("p".into()));
    live.observe(
        "s",
        "workspace_watch",
        "edit",
        "write",
        Some(&id("a")),
        t,
        1,
    );
    assert!(live.due(t + Duration::from_secs(60)).is_empty());
}

#[test]
fn reads_observer_states_and_empty_paths_are_nothing() {
    let t = Instant::now();
    let mut live = started(t);
    live.due(t + SETTLE);
    live.done("s", Finished::Done, t + SETTLE, 2);
    live.observe(
        "s",
        "claude_hooks",
        "read",
        "Read",
        Some(&id("b")),
        t + SETTLE,
        1,
    );
    live.observe(
        "s",
        "git_status",
        "observer_state",
        "available",
        None,
        t + SETTLE,
        1,
    );
    live.observe(
        "s",
        "workspace_watch",
        "edit",
        "write",
        Some(""),
        t + SETTLE,
        1,
    );
    assert!(live.due(t + Duration::from_secs(60)).is_empty());
    live.observe(
        "s",
        "workspace_watch",
        "edit",
        "write",
        Some(&id("a")),
        t + SETTLE,
        1,
    );
    let [delta] = <[Delta; 1]>::try_from(live.due(t + SETTLE + QUIET)).unwrap();
    assert_eq!(delta.paths, [b"a".to_vec()]);
}

#[test]
fn retained_ended_tasks_hear_saves_git_panel_writes_and_bases() {
    let t = Instant::now();
    let mut live = LiveSet {
        folders: Some(|_| true),
        ..Default::default()
    };
    live.retain("old", "p", PathBuf::from("/w/old"));
    // LM5a: told it doesn't run, once.
    let told = live.due(t + QUIET + QUIET);
    assert!(told.len() == 1 && !told[0].live && told[0].paths.is_empty());
    live.done("old", Finished::Done, t + QUIET + QUIET, 1);
    assert!(
        live.due(t + Duration::from_secs(60)).is_empty(),
        "nothing until something changes"
    );
    live.observe(
        "old",
        "workspace_watch",
        "edit",
        "write",
        Some(&id("a")),
        t,
        1,
    );
    assert!(
        live.due(t + Duration::from_secs(5)).is_empty(),
        "no watcher reaches an ended task"
    );
    live.written("old", &id("saved.md"), t, 1);
    assert_eq!(live.due(t + QUIET)[0].paths, [b"saved.md".to_vec()]);
    live.done("old", Finished::Done, t + QUIET, 1);
    live.relist("old", t + Duration::from_secs(2), 1);
    assert!(
        live.due(t + Duration::from_secs(3))[0].relist,
        "a Git panel write lists it again"
    );
    live.done("old", Finished::Done, t + Duration::from_secs(3), 1);
    live.base_changed("p", t + Duration::from_secs(4), 1);
    assert!(live.due(t + Duration::from_secs(5))[0].relist);
    // A later start takes it over.
    live.done("old", Finished::Done, t + Duration::from_secs(5), 1);
    live.start(
        "old",
        "p",
        PathBuf::from("/w/old"),
        t + Duration::from_secs(6),
        1,
    );
    assert!(live.due(t + Duration::from_secs(6) + SETTLE)[0].relist);
}

#[test]
fn a_task_whose_git_status_is_blind_is_listed_every_ten_seconds() {
    let start = Instant::now();
    let mut live = started(start);
    live.due(start + SETTLE);
    live.done("s", Finished::Done, start + SETTLE, 2);
    // Listed at SETTLE; blind from 5 s: listed again ten seconds after that listing.
    live.observe(
        "s",
        "git_status",
        "observer_state",
        "unavailable",
        None,
        start + Duration::from_secs(5),
        1,
    );
    assert!(
        live.due(start + SETTLE + Duration::from_secs(9)).is_empty(),
        "not before ten seconds"
    );
    let t = start + SETTLE + BLIND;
    let first = live.due(t);
    assert!(first.len() == 1 && first[0].relist, "blind: listed");
    live.done("s", Finished::Done, t, 1);
    assert!(
        live.due(t + Duration::from_secs(5)).is_empty(),
        "not before ten seconds"
    );
    assert!(live.due(t + BLIND)[0].relist, "every ten seconds");
    live.done("s", Finished::Done, t + BLIND, 1);
    // Seeing again: no more.
    live.observe(
        "s",
        "git_status",
        "observer_state",
        "available",
        None,
        t + BLIND,
        1,
    );
    assert!(live.due(t + Duration::from_secs(80)).is_empty());
    // Past its path limit (one gap, then nothing) counts as blind too: the gap
    // lists it, then every ten seconds; a file state means it sees again.
    live.observe(
        "s",
        "git_status",
        "observer_gap",
        "tracking_limit",
        None,
        t + Duration::from_secs(80),
        1,
    );
    assert!(live.due(t + Duration::from_secs(81))[0].relist);
    live.done("s", Finished::Done, t + Duration::from_secs(81), 1);
    assert!(live.due(t + Duration::from_secs(91))[0].relist);
    live.done("s", Finished::Done, t + Duration::from_secs(91), 1);
    live.observe(
        "s",
        "git_status",
        "file_state",
        "M.",
        Some(&id("x")),
        t + Duration::from_secs(92),
        1,
    );
    live.due(t + Duration::from_secs(94));
    live.done("s", Finished::Done, t + Duration::from_secs(94), 1);
    assert!(live.due(t + Duration::from_secs(120)).is_empty());
    // An ended blind task isn't listed.
    live.observe(
        "s",
        "git_status",
        "observer_state",
        "unavailable",
        None,
        t + Duration::from_secs(120),
        1,
    );
    live.stop("s");
    let told = live.due(t + Duration::from_secs(200));
    assert!(
        told.len() == 1 && !told[0].relist && !told[0].live,
        "told it ended, not listed"
    );
    live.done("s", Finished::Done, t + Duration::from_secs(200), 1);
    assert!(live.due(t + Duration::from_secs(300)).is_empty());
}

/// XP4: an `outside` edit names a file of another project: never the
/// task's own overlay.
#[test]
fn an_outside_edit_never_reaches_the_tasks_overlay() {
    let now = Instant::now();
    let mut live = started(now);
    live.observe(
        "s",
        "claude_hooks",
        "outside",
        "edit",
        Some(&id("src/a.rs")),
        now,
        1,
    );
    live.observe(
        "s",
        "codex_hooks",
        "outside",
        "edit",
        Some(&id("src/a.rs")),
        now,
        1,
    );
    assert!(live.sessions["s"].dirty.is_empty());
    live.observe(
        "s",
        "claude_hooks",
        "edit",
        "Edit",
        Some(&id("src/a.rs")),
        now,
        1,
    );
    assert_eq!(live.sessions["s"].dirty.len(), 1);
}

#[test]
fn a_task_whose_folder_is_gone_is_no_longer_followed_once() {
    let t = Instant::now();
    let mut live = LiveSet {
        folders: Some(|path| path != std::path::Path::new("/w/gone")),
        ..Default::default()
    };
    live.retain("kept", "p", PathBuf::from("/w/kept"));
    live.retain("gone", "p", PathBuf::from("/w/gone"));
    live.base_changed("p", t, 1);
    let due = live.due(t + LATENCY);
    assert_eq!(
        due.iter().map(|d| d.session.as_str()).collect::<Vec<_>>(),
        ["kept"]
    );
    assert_eq!(live.take_gone(), [("p".to_owned(), "gone".to_owned())]);
    assert!(live.take_gone().is_empty(), "told once");
    live.done("kept", Finished::Done, t + LATENCY, 1);
    // The next base asks the kept task only; the gone one isn't there to ask.
    live.base_changed("p", t + LATENCY, 1);
    let due = live.due(t + LATENCY * 2);
    assert_eq!(
        due.iter().map(|d| d.session.as_str()).collect::<Vec<_>>(),
        ["kept"]
    );
    assert!(live.take_gone().is_empty());
    // A resume follows it again.
    live.start("gone", "p", PathBuf::from("/w/back"), t + LATENCY * 2, 1);
    assert!(live
        .due(t + LATENCY * 3)
        .iter()
        .any(|d| d.session == "gone"));
}

#[test]
fn only_a_folder_with_nothing_at_its_path_is_gone() {
    let dir = tempfile::tempdir().unwrap();
    assert!(!folder_gone(dir.path()));
    assert!(folder_gone(&dir.path().join("missing")));
    // A file in its place isn't gone: its delta fails and is logged once.
    std::fs::write(dir.path().join("file"), "").unwrap();
    assert!(!folder_gone(&dir.path().join("file")));
}
