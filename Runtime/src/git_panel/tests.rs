use super::*;

#[test]
fn urls_lose_credentials_queries_and_fragments() {
    assert_eq!(
        redact_url("https://user:token@example.com/x.git?y"),
        "https://example.com/x.git"
    );
    assert_eq!(
        redact_url("https://ghp_abc123@github.com/o/r.git#frag"),
        "https://github.com/o/r.git"
    );
    assert_eq!(
        redact_url("git@github.com:owner/repo.git"),
        "git@github.com:owner/repo.git"
    );
    assert_eq!(
        redact_url("ssh://git@host:2222/x.git"),
        "ssh://host:2222/x.git"
    );
    assert_eq!(redact_url("me:secret@host:repo.git"), "host:repo.git");
    assert_eq!(redact_url("/Users/me/origin.git"), "/Users/me/origin.git");
    assert!(!redact_url("https://a\nb@host/x").contains('\n'));
    assert!(redact_url(&format!("https://h/{}", "x".repeat(5000))).len() <= PATH_LIMIT);
}

#[test]
fn task_branches_name_existing_tasks_only() {
    let sessions: HashSet<String> = ["9bc18147-1247".to_owned()].into();
    assert_eq!(
        task_for_branch("atlas/9bc18147-1247", &sessions).as_deref(),
        Some("9bc18147-1247")
    );
    assert_eq!(task_for_branch("atlas/unknown", &sessions), None);
    assert_eq!(task_for_branch("main", &sessions), None);
    assert_eq!(
        task_for_branch("feature/atlas/9bc18147-1247", &sessions),
        None
    );
    assert_eq!(task_for_branch("Atlas/9bc18147-1247", &sessions), None);
}

fn parse(output: &[u8]) -> Status {
    let mut status = Status::default();
    let mut skip = false;
    for record in output.split(|b| *b == 0) {
        if !status_record(&mut status, record, &mut skip) {
            break;
        }
    }
    status
}

#[test]
fn status_headers_and_counts() {
    let status = parse(
        b"# branch.oid 1111111111111111111111111111111111111111\0# branch.head main\0# branch.upstream origin/main\0# branch.ab +2 -3\0\
1 M. N... 100644 100644 100644 a b staged.txt\0\
1 .M N... 100644 100644 100644 a b unstaged.txt\0\
1 MM N... 100644 100644 100644 a b both.txt\0\
2 R. N... 100644 100644 100644 a b R100 new.txt\0old.txt\0\
u UU N... 100644 100644 100644 100644 a b c conflict.txt\0\
? untracked.txt\0",
    );
    assert_eq!(
        status.head.as_deref(),
        Some("1111111111111111111111111111111111111111")
    );
    assert_eq!(status.branch.as_deref(), Some(&b"main"[..]));
    assert!(!status.detached);
    assert_eq!(status.ahead_behind, Some((2, 3)));
    assert_eq!((status.staged, status.unstaged, status.unmerged), (3, 2, 1));
    assert_eq!(status.untracked, Some(1));
    assert!(status.tracked_changes());
    let detached = parse(b"# branch.oid (initial)\0# branch.head (detached)\0");
    assert!(detached.detached && detached.branch.is_none() && detached.head.is_none());
    assert!(!detached.tracked_changes());
    // The untracked count stops at its cap.
    let many: Vec<u8> = (0..UNTRACKED + 5)
        .flat_map(|i| format!("? f{i}\0").into_bytes())
        .collect();
    let capped = parse(&many);
    assert_eq!(capped.untracked, Some(UNTRACKED));
    assert!(capped.untracked_truncated);
}

#[test]
fn branches_and_tracking() {
    let (branches, skipped) = parse_branches(
        b"refs/heads/main\0aaa\0refs/remotes/origin/main\0origin\0refs/heads/main\0ahead 1, behind 2\0*\n\
refs/heads/topic\0bbb\0\0\0\0\0 \n\
refs/heads/old\0ccc\0refs/remotes/origin/old\0origin\0refs/heads/old\0gone\0 \n\
refs/heads/even\0ddd\0refs/remotes/origin/even\0origin\0refs/heads/even\0\0 \n\
garbage\n",
    );
    assert_eq!(skipped, 1);
    assert_eq!(branches.len(), 4);
    let main = &branches[0];
    assert!(main.current);
    assert_eq!(
        (main.ahead, main.behind, main.gone),
        (Some(1), Some(2), false)
    );
    assert_eq!(main.upstream_short().as_deref(), Some("origin/main"));
    assert_eq!(branches[1].upstream_ref, None);
    assert_eq!((branches[1].ahead, branches[1].current), (None, false));
    assert!(branches[2].gone);
    assert_eq!((branches[3].ahead, branches[3].behind), (Some(0), Some(0)));
}

#[test]
fn operate_requests_are_checked_before_any_work() {
    let ok = |params: Value| parse_operate(&params).unwrap().1.map(|(kind, _)| kind);
    assert_eq!(ok(json!({"id":"p","operation":"fetch"})), Ok(Kind::Fetch));
    assert_eq!(ok(json!({"id":"p","operation":"pull"})), Ok(Kind::Pull));
    assert_eq!(
        ok(json!({"id":"p","operation":"push","confirmed":true})),
        Ok(Kind::Push)
    );
    // v2: what the confirmation showed comes along.
    let head = "a".repeat(40);
    assert_eq!(
        parse_operate(&json!({"id":"p","operation":"push","confirmed":true,
            "expected_branch":"main","expected_head":head,"expected_upstream":""}))
        .unwrap()
        .1
        .unwrap(),
        (
            Kind::Push,
            Expected {
                branch: Some("main".into()),
                head: Some(head.clone()),
                upstream: Some(String::new()),
            }
        )
    );
    assert_eq!(
        ok(json!({"id":"p","operation":"push"})).unwrap_err()["reason"],
        "not_confirmed"
    );
    assert_eq!(
        ok(json!({"id":"p","operation":"switch","branch":"topic","confirmed":false})).unwrap_err()
            ["reason"],
        "not_confirmed"
    );
    assert_eq!(
        ok(json!({"id":"p","operation":"switch","branch":"topic","confirmed":true})),
        Ok(Kind::Switch("topic".into()))
    );
    for bad in [
        json!({"id":"p","operation":"rebase"}),
        json!({"id":"p","operation":"switch","confirmed":true}),
        json!({"id":"p","operation":"switch","branch":"-f","confirmed":true}),
        json!({"id":"p","operation":"switch","branch":"","confirmed":true}),
        json!({"id":"p","operation":"switch","branch":"a\nb","confirmed":true}),
        json!({"id":"p","operation":"fetch","branch":"main"}),
        json!({"id":"p","operation":"push","confirmed":true,"force":true}),
        json!({"operation":"fetch"}),
        json!({"id":"p","operation":"fetch","expected_branch":"main"}),
        json!({"id":"p","operation":"switch","branch":"b","confirmed":true,"expected_head":"a".repeat(40)}),
        json!({"id":"p","operation":"push","confirmed":true,"expected_head":"abc"}),
        json!({"id":"p","operation":"push","confirmed":true,"expected_head":"g".repeat(40)}),
        json!({"id":"p","operation":"pull","expected_branch":""}),
        json!({"id":"p","operation":"pull","expected_branch":"a\nb"}),
    ] {
        assert!(parse_operate(&bad).is_err(), "{bad}");
    }
}

#[test]
fn failures_are_named_by_their_cause() {
    assert_eq!(
        classify("fatal: could not read Username for 'https://x': terminal prompts disabled").0,
        "auth_failed"
    );
    assert_eq!(
        classify(" ! [rejected]        main -> main (non-fast-forward)").0,
        "rejected"
    );
    assert_eq!(
        classify("fatal: unable to access 'https://127.0.0.1:1/x.git/': Failed to connect").0,
        "remote_unreachable"
    );
    assert_eq!(
        classify(
            "error: The following untracked working tree files would be overwritten by checkout"
        )
        .0,
        "would_overwrite"
    );
    assert_eq!(classify("something else").0, "git_failed");
}

fn git(dir: &Path, args: &[&str]) -> String {
    let output = std::process::Command::new(crate::platform::git())
        .args([
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "commit.gpgsign=false",
            "-c",
            "user.name=T",
            "-c",
            "user.email=t@example.invalid",
        ])
        .arg("-C")
        .arg(dir)
        .args(args)
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .output()
        .unwrap();
    assert!(output.status.success(), "git {args:?}: {output:?}");
    String::from_utf8(output.stdout).unwrap().trim().to_owned()
}

/// Runs `kind` in `root` to its end: `operate`'s reply and the record.
fn operate_in(root: &Path, kind: Kind) -> (Value, Value) {
    let common = PathBuf::from(git(
        root,
        &["rev-parse", "--path-format=absolute", "--git-common-dir"],
    ));
    let record = Arc::new(Mutex::new(Record::new(kind)));
    let job = Job {
        root: root.to_owned(),
        common,
        project: "unit-test".into(),
        data: root.join(".git").join("gp3-test-markers"),
        record: Arc::clone(&record),
        cancel: Arc::new(AtomicBool::new(false)),
        expected: Expected::default(),
    };
    let mut reply = None;
    run(job, |result| reply = Some(result.unwrap()));
    let record = lock(&record).to_json(false);
    (reply.unwrap(), record)
}

#[test]
fn outcomes_are_verified_from_refs() {
    let dir = tempfile::tempdir().unwrap();
    let base = dir.path().canonicalize().unwrap();
    let origin = base.join("origin.git");
    let repo = base.join("repo");
    let other = base.join("other");
    git(
        &base,
        &[
            "init",
            "-q",
            "--bare",
            "-b",
            "main",
            origin.to_str().unwrap(),
        ],
    );
    git(&base, &["init", "-q", "-b", "main", repo.to_str().unwrap()]);
    std::fs::write(repo.join("a.txt"), "a\n").unwrap();
    git(&repo, &["add", "-A"]);
    git(&repo, &["commit", "-qm", "a"]);
    git(
        &repo,
        &["remote", "add", "origin", origin.to_str().unwrap()],
    );
    // The account's own hooks never run here.
    git(&repo, &["config", "core.hooksPath", "/dev/null"]);
    git(&repo, &["push", "-q", "-u", "origin", "main"]);
    git(&repo, &["branch", "topic"]);
    // Switch: verified by HEAD naming the branch at its commit.
    let (reply, record) = operate_in(&repo, Kind::Switch("topic".into()));
    assert_eq!(reply["result"], "started", "{reply}");
    assert_eq!(record["state"], "succeeded", "{record}");
    assert_eq!(record["changed"]["branch_after"], "topic");
    assert_eq!(git(&repo, &["symbolic-ref", "HEAD"]), "refs/heads/topic");
    // Exact names only.
    let (reply, record) = operate_in(&repo, Kind::Switch("MAIN".into()));
    assert_eq!(
        (reply["result"].as_str(), reply["reason"].as_str()),
        (Some("refused"), Some("branch_not_found"))
    );
    assert_eq!(record["state"], "refused");
    git(&repo, &["switch", "-q", "main"]);
    // Pull of diverged work: failed, HEAD unchanged, no commit made.
    git(
        &base,
        &[
            "clone",
            "-q",
            origin.to_str().unwrap(),
            other.to_str().unwrap(),
        ],
    );
    std::fs::write(other.join("b.txt"), "b\n").unwrap();
    git(&other, &["add", "-A"]);
    git(&other, &["commit", "-qm", "b"]);
    git(&other, &["push", "-q", "origin", "main"]);
    let theirs = git(&other, &["rev-parse", "HEAD"]);
    // Behind only: fast-forwarded to the upstream's commit.
    let before = git(&repo, &["rev-parse", "HEAD"]);
    let (_, record) = operate_in(&repo, Kind::Pull);
    assert_eq!(record["state"], "succeeded", "{record}");
    assert_eq!(record["changed"]["head_before"], json!(before));
    assert_eq!(record["changed"]["head_after"], json!(theirs));
    assert_eq!(git(&repo, &["rev-parse", "HEAD"]), theirs);
    std::fs::write(other.join("c.txt"), "c\n").unwrap();
    git(&other, &["add", "-A"]);
    git(&other, &["commit", "-qm", "c"]);
    git(&other, &["push", "-q", "origin", "main"]);
    std::fs::write(repo.join("d.txt"), "d\n").unwrap();
    git(&repo, &["add", "-A"]);
    git(&repo, &["commit", "-qm", "d"]);
    let mine = git(&repo, &["rev-parse", "HEAD"]);
    git(&repo, &["config", "pull.rebase", "true"]);
    let (_, record) = operate_in(&repo, Kind::Pull);
    assert_eq!(
        (record["state"].as_str(), record["reason"].as_str()),
        (Some("failed"), Some("diverged")),
        "{record}"
    );
    assert_eq!(git(&repo, &["rev-parse", "HEAD"]), mine);
    // Push rejected (behind): failed, never forced; the remote keeps its commit.
    let remote = git(&origin, &["rev-parse", "refs/heads/main"]);
    let (_, record) = operate_in(&repo, Kind::Push);
    assert_eq!(
        (record["state"].as_str(), record["reason"].as_str()),
        (Some("failed"), Some("rejected")),
        "{record}"
    );
    assert_eq!(git(&origin, &["rev-parse", "refs/heads/main"]), remote);
    // A pushed branch: verified by its remote-tracking branch.
    git(&repo, &["switch", "-q", "topic"]);
    let (_, record) = operate_in(&repo, Kind::Push);
    assert_eq!(record["state"], "succeeded", "{record}");
    assert_eq!(record["reason"], Value::Null);
    assert_eq!(
        record["changed"]["upstream_after"],
        json!(git(&repo, &["rev-parse", "topic"]))
    );
}

#[test]
fn replies_stay_under_their_limit() {
    let branches: Vec<Value> = (0..3000)
        .map(|i| json!({"name": format!("{i}{}", "b".repeat(250)), "checked_out_at": "p".repeat(600)}))
        .collect();
    let mut reply = json!({"branches": branches, "commits": [], "branches_truncated": false});
    bound(&mut reply);
    assert!(serde_json::to_vec(&reply).unwrap().len() <= REPLY_LIMIT);
    assert_eq!(reply["branches_truncated"], true);
    assert!(!reply["branches"].as_array().unwrap().is_empty());
}
