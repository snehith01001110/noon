//! GP3: the project's own checkout as a repository. `project.repository.status`
//! reads its branch, upstream, working tree, history and branches (read-only,
//! on the inspection lane, with `review::GitReader`: no hooks, filters,
//! fsmonitor or lazy fetches). `project.repository.operate` runs one of
//! fetch, pull (fast-forward only), push (the current branch, never forced)
//! and switch (to an existing local branch) on a worker of its own, as the
//! user's Git (`git_ops::user_git`), one per project at a time; its progress
//! is read with `project.repository.operation` and it is stopped with
//! `project.repository.cancel` (SIGINT, then SIGTERM, then SIGKILL to its
//! process group). Merge never pushes; only `operate push` does.
use crate::{
    git_ops::{self, Tail},
    review::{self, GitReader},
};
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashSet},
    ffi::OsStr,
    os::unix::ffi::OsStrExt,
    path::{Path, PathBuf},
    process::Command,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

pub const PANEL_CAPABILITY: &str = "repository_panel_v1";
pub const OPERATIONS_CAPABILITY: &str = "repository_operations_v1";
/// `operate` takes `expected_branch`, `expected_head` and `expected_upstream`
/// for a pull or push (what the confirmation showed), and a push sends that
/// exact commit (GP4 review).
pub const OPERATIONS_V2_CAPABILITY: &str = "repository_operations_v2";

/// Commits listed from HEAD.
const COMMITS: usize = 60;
/// Local branches listed (most recently committed first).
const BRANCHES: usize = 500;
/// Untracked files counted before the count stops.
const UNTRACKED: u64 = 10_000;
/// Remotes listed.
const REMOTES: usize = 50;
/// Worktrees read for `checked_out_at`.
const WORKTREES: usize = 2_000;
/// Decorations listed per commit.
const REFS_PER_COMMIT: usize = 10;
/// Longest kept name (a branch, a ref, an upstream) and other texts, in bytes.
const NAME_LIMIT: usize = 255;
const SUBJECT_LIMIT: usize = 300;
const PATH_LIMIT: usize = 1024;
/// The largest status reply; branches, then commits, are dropped past it.
const REPLY_LIMIT: usize = 1024 * 1024;
/// How long one status read may take.
const READ_SECONDS: u64 = 8;
/// Fetch, pull and push talk to a remote (and run hooks such as pre-push).
const NETWORK_DEADLINE: Duration = Duration::from_secs(600);
/// Switch changes the working tree (and runs post-checkout).
const SWITCH_DEADLINE: Duration = Duration::from_secs(60);

fn deadline(normal: Duration) -> Duration {
    // Test-only: lets the suite reach `timeout` quickly. Debug builds only.
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_TEST_REPOSITORY_DEADLINE_MS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        return Duration::from_millis(ms.max(100));
    }
    normal
}

/// Text from Git, valid UTF-8 (lossy) and at most `limit` bytes.
fn text(raw: &[u8], limit: usize) -> String {
    let mut out = String::from_utf8_lossy(raw).into_owned();
    if out.len() > limit {
        let mut cut = limit;
        while !out.is_char_boundary(cut) {
            cut -= 1;
        }
        out.truncate(cut);
    }
    out
}

/// A remote's URL as shown: no user name or password, no query or fragment
/// (tokens travel there), and credential fields redacted.
pub fn redact_url(url: &str) -> String {
    let mut value = url.trim().to_owned();
    if let Some(scheme) = value.find("://") {
        if let Some(cut) = value[scheme + 3..].find(['?', '#']) {
            value.truncate(scheme + 3 + cut);
        }
    } else if let Some(at) = value.find('@') {
        // `user:password@host:path` is no valid scp-like address, but a
        // password must never be shown.
        if !value[..at].contains('/') && value[..at].contains(':') {
            value.drain(..=at);
        }
    }
    let value = crate::architecture::text::redact(&value);
    let clean: String = value
        .chars()
        .map(|c| if c.is_control() { '\u{FFFD}' } else { c })
        .collect();
    text(clean.as_bytes(), PATH_LIMIT)
}

/// The task a branch belongs to: `atlas/<id>` when `<id>` is a task of this
/// project.
pub fn task_for_branch(name: &str, sessions: &HashSet<String>) -> Option<String> {
    name.strip_prefix("atlas/")
        .filter(|id| sessions.contains(*id))
        .map(str::to_owned)
}

/// What `git status --porcelain=v2 --branch` says.
#[derive(Debug, Default, PartialEq)]
pub struct Status {
    pub head: Option<String>,
    /// The checked-out branch's raw name; None when detached (or unknown).
    pub branch: Option<Vec<u8>>,
    pub detached: bool,
    pub ahead_behind: Option<(u64, u64)>,
    pub staged: u64,
    pub unstaged: u64,
    pub unmerged: u64,
    /// None when not counted (the listing ran out of time without them).
    pub untracked: Option<u64>,
    pub untracked_truncated: bool,
}
impl Status {
    /// Changes Git would carry into, or lose in, a pull or a switch.
    pub fn tracked_changes(&self) -> bool {
        self.staged + self.unstaged + self.unmerged > 0
    }
    fn dirty(&self) -> Value {
        json!({"staged":self.staged,"unstaged":self.unstaged,"unmerged":self.unmerged,
            "untracked":self.untracked,"untracked_truncated":self.untracked_truncated})
    }
}

/// Parses one `status --porcelain=v2 -z --branch` record into `status`;
/// returns false to stop reading (the untracked count reached its cap).
fn status_record(status: &mut Status, record: &[u8], skip_next: &mut bool) -> bool {
    if std::mem::take(skip_next) {
        // The original path of a rename (`2` records).
        return true;
    }
    if let Some(header) = record.strip_prefix(b"# ") {
        if let Some(oid) = header.strip_prefix(b"branch.oid ") {
            status.head = (oid != b"(initial)").then(|| text(oid, 64));
        } else if let Some(head) = header.strip_prefix(b"branch.head ") {
            status.detached = head == b"(detached)";
            status.branch = (!status.detached).then(|| head.to_vec());
        } else if let Some(ab) = header.strip_prefix(b"branch.ab ") {
            let text = String::from_utf8_lossy(ab);
            let mut parts = text.split(' ');
            let ahead = parts.next().and_then(|a| a.strip_prefix('+')?.parse().ok());
            let behind = parts.next().and_then(|b| b.strip_prefix('-')?.parse().ok());
            if let (Some(a), Some(b)) = (ahead, behind) {
                status.ahead_behind = Some((a, b));
            }
        }
        return true;
    }
    match record.first() {
        Some(b'1' | b'2') => {
            let xy = record.get(2..4).unwrap_or(b"..");
            if xy[0] != b'.' {
                status.staged += 1;
            }
            if xy[1] != b'.' {
                status.unstaged += 1;
            }
            *skip_next = record[0] == b'2';
        }
        Some(b'u') => status.unmerged += 1,
        Some(b'?') => {
            let count = status.untracked.get_or_insert(0);
            *count += 1;
            if *count >= UNTRACKED {
                status.untracked_truncated = true;
                return false;
            }
        }
        _ => {}
    }
    true
}

/// The checkout's status. Untracked files are counted unless that runs out
/// of time (a huge unignored folder), when they are left uncounted.
pub fn read_status(reader: &GitReader) -> Result<Status> {
    let base = [
        "status",
        "--porcelain=v2",
        "-z",
        "--branch",
        "--no-renames",
        "--ignore-submodules=dirty",
    ];
    let read = |untracked: &str| -> Result<Status> {
        let mut status = Status::default();
        let mut skip = false;
        let mut args: Vec<&str> = base.to_vec();
        args.push(untracked);
        reader.records(&args, None, 64 * 1024, READ_SECONDS, &mut |record| {
            status_record(&mut status, record, &mut skip)
        })?;
        Ok(status)
    };
    match read("--untracked-files=normal") {
        Ok(mut status) => {
            status.untracked.get_or_insert(0);
            Ok(status)
        }
        Err(error) if error.to_string().contains("timed out") => read("--untracked-files=no"),
        Err(error) => Err(error),
    }
}

/// A local branch from `for-each-ref`.
#[derive(Debug, Default, Clone)]
pub struct Branch {
    /// The name after `refs/heads/`, raw.
    pub raw: Vec<u8>,
    pub sha: String,
    /// The upstream's full ref (`refs/remotes/origin/main`), raw.
    pub upstream_ref: Option<Vec<u8>>,
    /// The upstream's remote (`origin`; `.` for a local branch).
    pub remote: Option<Vec<u8>>,
    /// The branch on the remote (`refs/heads/main`).
    pub remote_ref: Option<Vec<u8>>,
    pub ahead: Option<u64>,
    pub behind: Option<u64>,
    pub gone: bool,
    pub current: bool,
}
impl Branch {
    fn name(&self) -> String {
        text(&self.raw, NAME_LIMIT)
    }
    fn upstream_short(&self) -> Option<String> {
        self.upstream_ref.as_ref().map(|r| {
            let short = r
                .strip_prefix(b"refs/remotes/")
                .or_else(|| r.strip_prefix(b"refs/heads/"))
                .unwrap_or(r);
            text(short, NAME_LIMIT)
        })
    }
}

/// `%(upstream:track,nobracket)`: `ahead 1, behind 2`, `gone`, or empty.
fn parse_track(track: &[u8]) -> (Option<u64>, Option<u64>, bool) {
    let track = String::from_utf8_lossy(track);
    if track.trim() == "gone" {
        return (None, None, true);
    }
    let (mut ahead, mut behind) = (0, 0);
    for part in track.split(',') {
        let part = part.trim();
        if let Some(n) = part.strip_prefix("ahead ") {
            ahead = n.parse().unwrap_or(0);
        } else if let Some(n) = part.strip_prefix("behind ") {
            behind = n.parse().unwrap_or(0);
        }
    }
    (Some(ahead), Some(behind), false)
}

const BRANCH_FORMAT: &str = "--format=%(refname)%00%(objectname)%00%(upstream)%00%(upstream:remotename)%00%(upstream:remoteref)%00%(upstream:track,nobracket)%00%(HEAD)";
const BRANCH_FORMAT_UNTRACKED: &str = "--format=%(refname)%00%(objectname)%00%(upstream)%00%(upstream:remotename)%00%(upstream:remoteref)%00%00%(HEAD)";

/// Parses `for-each-ref` output in `BRANCH_FORMAT`. Refnames hold no newline
/// or NUL; a line that doesn't parse is skipped and counted.
fn parse_branches(output: &[u8]) -> (Vec<Branch>, usize) {
    let mut branches = vec![];
    let mut skipped = 0;
    for line in output.split(|b| *b == b'\n').filter(|l| !l.is_empty()) {
        let fields: Vec<&[u8]> = line.split(|b| *b == 0).collect();
        let Some(raw) = fields
            .first()
            .and_then(|r| r.strip_prefix(b"refs/heads/"))
            .filter(|_| fields.len() == 7)
        else {
            skipped += 1;
            continue;
        };
        let some = |field: &[u8]| (!field.is_empty()).then(|| field.to_vec());
        let upstream_ref = some(fields[2]);
        let (ahead, behind, gone) = if upstream_ref.is_some() {
            parse_track(fields[5])
        } else {
            (None, None, false)
        };
        branches.push(Branch {
            raw: raw.to_vec(),
            sha: text(fields[1], 64),
            upstream_ref,
            remote: some(fields[3]),
            remote_ref: some(fields[4]),
            ahead,
            behind,
            gone,
            current: fields[6] == b"*",
        });
    }
    (branches, skipped)
}

/// Local branches: all of them (`limit` None, without ahead/behind), or the
/// `limit` most recently committed with ahead/behind. The second value is
/// whether some were left out.
pub fn read_branches(reader: &GitReader, limit: Option<usize>) -> Result<(Vec<Branch>, bool)> {
    let count = limit.map(|n| format!("--count={}", n + 1));
    let mut args = vec![
        "for-each-ref",
        if limit.is_some() {
            BRANCH_FORMAT
        } else {
            BRANCH_FORMAT_UNTRACKED
        },
        "--sort=-committerdate",
    ];
    if let Some(count) = &count {
        args.push(count);
    }
    args.push("refs/heads/");
    let (mut branches, skipped) = parse_branches(&reader.bytes(&args)?);
    let mut truncated = skipped > 0;
    if let Some(limit) = limit {
        if branches.len() > limit {
            branches.truncate(limit);
            truncated = true;
        }
    }
    Ok((branches, truncated))
}

/// One branch, by its exact raw name (none when it doesn't exist under exactly
/// that name: on a case-insensitive volume `refs/heads/Main` finds `main`'s
/// file, so names are compared byte for byte).
fn branch_named(reader: &GitReader, raw: &[u8], track: bool) -> Result<Option<Branch>> {
    let mut pattern = b"refs/heads/".to_vec();
    pattern.extend_from_slice(raw);
    let output = reader.os_bytes(&[
        OsStr::new("for-each-ref"),
        OsStr::new(if track {
            BRANCH_FORMAT
        } else {
            BRANCH_FORMAT_UNTRACKED
        }),
        OsStr::from_bytes(&pattern),
    ])?;
    let (branches, _) = parse_branches(&output);
    Ok(branches.into_iter().find(|b| b.raw == raw))
}

/// A worktree from `git worktree list --porcelain -z`.
#[derive(Debug, Default, Clone)]
pub struct Worktree {
    pub path: Vec<u8>,
    /// Its branch's full ref, when one is checked out.
    pub branch: Option<Vec<u8>>,
    pub prunable: bool,
}

pub fn read_worktrees(reader: &GitReader) -> Result<Vec<Worktree>> {
    let mut worktrees: Vec<Worktree> = vec![];
    let mut current: Option<Worktree> = None;
    reader.records(
        &["worktree", "list", "--porcelain", "-z"],
        None,
        64 * 1024,
        READ_SECONDS,
        &mut |record| {
            if record.is_empty() {
                if let Some(done) = current.take() {
                    worktrees.push(done);
                }
                return worktrees.len() < WORKTREES;
            }
            if let Some(path) = record.strip_prefix(b"worktree ") {
                if let Some(done) = current.replace(Worktree {
                    path: path.to_vec(),
                    ..Default::default()
                }) {
                    worktrees.push(done);
                }
            } else if let Some(worktree) = current.as_mut() {
                if let Some(branch) = record.strip_prefix(b"branch ") {
                    worktree.branch = Some(branch.to_vec());
                } else if record.starts_with(b"prunable") {
                    worktree.prunable = true;
                }
            }
            true
        },
    )?;
    worktrees.extend(current);
    Ok(worktrees)
}

/// Where a branch is checked out, by full ref.
fn checkouts(worktrees: &[Worktree]) -> BTreeMap<Vec<u8>, &Worktree> {
    worktrees
        .iter()
        .filter_map(|w| Some((w.branch.clone()?, w)))
        .collect()
}

fn same_path(a: &[u8], b: &Path) -> bool {
    let a = Path::new(OsStr::from_bytes(a));
    a == b
        || a.canonicalize()
            .ok()
            .zip(b.canonicalize().ok())
            .is_some_and(|(a, b)| a == b)
}

/// Remotes and their URLs (the first `remote.<name>.url`), in config order.
fn read_remotes(reader: &GitReader) -> Result<Vec<(String, String)>> {
    let (_, output, _) = reader.status_bytes(
        &["config", "-z", "--get-regexp", r"^remote\..*\.url$"],
        1024 * 1024,
    )?;
    let mut remotes: Vec<(String, String)> = vec![];
    for record in output.split(|b| *b == 0).filter(|r| !r.is_empty()) {
        let (key, value) = match record.iter().position(|b| *b == b'\n') {
            Some(newline) => (&record[..newline], &record[newline + 1..]),
            None => (record, &b""[..]),
        };
        let Some(name) = key
            .strip_prefix(b"remote.")
            .and_then(|k| k.strip_suffix(b".url"))
        else {
            continue;
        };
        let name = text(name, NAME_LIMIT);
        if remotes.iter().any(|(known, _)| *known == name) {
            continue;
        }
        remotes.push((name, redact_url(&String::from_utf8_lossy(value))));
        if remotes.len() >= REMOTES {
            break;
        }
    }
    Ok(remotes)
}

/// The commit `rev` names, or None.
fn resolve(reader: &GitReader, rev: &[u8]) -> Result<Option<String>> {
    let mut spec = rev.to_vec();
    spec.extend_from_slice(b"^{commit}");
    let (missing, output, _) = reader.os_status_bytes(
        &[
            OsStr::new("rev-parse"),
            OsStr::new("--verify"),
            OsStr::new("--quiet"),
            OsStr::new("--end-of-options"),
            OsStr::from_bytes(&spec),
        ],
        4096,
    )?;
    Ok((!missing)
        .then(|| text(output.trim_ascii(), 64))
        .filter(|s| !s.is_empty()))
}

/// Whether `ancestor` is an ancestor of (or is) `descendant`.
fn is_ancestor(reader: &GitReader, ancestor: &str, descendant: &str) -> Result<bool> {
    let (not, _, _) =
        reader.status_bytes(&["merge-base", "--is-ancestor", ancestor, descendant], 0)?;
    Ok(!not)
}

fn last_fetch(reader: &GitReader) -> Option<i64> {
    let path = reader
        .text(&[
            "rev-parse",
            "--path-format=absolute",
            "--git-path",
            "FETCH_HEAD",
        ])
        .ok()?;
    let modified = std::fs::metadata(path).ok()?.modified().ok()?;
    Some(
        modified
            .duration_since(std::time::UNIX_EPOCH)
            .ok()?
            .as_millis() as i64,
    )
}

fn read_commits(reader: &GitReader) -> Result<Vec<Value>> {
    let count = format!("--max-count={COMMITS}");
    let mut fields: Vec<Vec<u8>> = vec![];
    let mut commits = vec![];
    reader.records(
        &[
            "log",
            "-z",
            &count,
            "--no-show-signature",
            "--no-color",
            "--format=%H%x00%h%x00%s%x00%an%x00%at%x00%P%x00%D",
            "HEAD",
            "--",
        ],
        None,
        4 * 1024 * 1024,
        READ_SECONDS,
        &mut |record| {
            fields.push(record.to_vec());
            if fields.len() == 7 {
                let f = std::mem::take(&mut fields);
                let refs: Vec<String> = f[6]
                    .split(|b| *b == b',')
                    .map(|r| text(r.trim_ascii(), NAME_LIMIT))
                    .filter(|r| !r.is_empty())
                    .take(REFS_PER_COMMIT)
                    .collect();
                let parents: Vec<String> = f[5]
                    .split(|b| *b == b' ')
                    .filter(|p| !p.is_empty())
                    .take(8)
                    .map(|p| text(p, 64))
                    .collect();
                commits.push(json!({
                    "sha": text(&f[0], 64),
                    "short": text(&f[1], 64),
                    "subject": text(&f[2], SUBJECT_LIMIT),
                    "author": text(&f[3], NAME_LIMIT),
                    "time": String::from_utf8_lossy(&f[4]).parse::<i64>().unwrap_or(0),
                    "parents": parents,
                    "refs": refs,
                }));
            }
            commits.len() < COMMITS
        },
    )?;
    Ok(commits)
}

/// Remote-tracking branches, without `<remote>/HEAD` links.
fn remote_branch_count(reader: &GitReader) -> Result<u64> {
    let output = reader.bytes(&[
        "for-each-ref",
        "--format=%(if)%(symref)%(then)l%(else)r%(end)",
        "refs/remotes/",
    ])?;
    Ok(output.iter().filter(|b| **b == b'r').count() as u64)
}

/// `project.repository.status`: a read-only summary of the project's checkout.
/// `sessions` are this project's task ids; `operation` the running or last
/// operation's summary.
pub fn status(
    root: &Path,
    common: &Path,
    sessions: &HashSet<String>,
    operation: Value,
) -> Result<Value> {
    let reader = GitReader::until(root, Instant::now() + Duration::from_secs(14))?;
    review::verify_identity(&reader, common)
        .context("The project's folder is no longer the repository Noon added")?;
    let status = read_status(&reader)?;
    let (mut branches, mut truncated) = read_branches(&reader, Some(BRANCHES))?;
    let current = status.branch.clone();
    if let Some(raw) = &current {
        if !branches.iter().any(|b| &b.raw == raw) {
            if let Some(branch) = branch_named(&reader, raw, true)? {
                branches.insert(0, branch);
            }
        }
    }
    // The current branch first, then most recently committed.
    branches.sort_by_key(|b| !b.current);
    let worktrees = read_worktrees(&reader)?;
    let checked_out = checkouts(&worktrees);
    let upstream = current
        .as_ref()
        .and_then(|raw| branches.iter().find(|b| &b.raw == raw))
        .filter(|b| b.upstream_ref.is_some())
        .map(|b| {
            let (ahead, behind) = match status.ahead_behind {
                Some((a, b)) => (Some(a), Some(b)),
                None => (b.ahead, b.behind),
            };
            json!({
                "remote": b.remote.as_deref().map(|r| text(r, NAME_LIMIT)),
                "branch": b.remote_ref.as_deref().map(|r| text(r.strip_prefix(b"refs/heads/").unwrap_or(r), NAME_LIMIT)),
                "ref": b.upstream_short(),
                "ahead": ahead,
                "behind": behind,
                "gone": b.gone,
            })
        });
    let branch_values: Vec<Value> = branches
        .iter()
        .filter(|b| {
            let fits = b.raw.len() <= NAME_LIMIT;
            truncated |= !fits;
            fits
        })
        .map(|b| {
            let name = b.name();
            let mut full = b"refs/heads/".to_vec();
            full.extend_from_slice(&b.raw);
            let at = checked_out.get(&full);
            json!({
                "name": name,
                "sha": b.sha,
                "upstream": b.upstream_short(),
                "upstream_gone": b.gone,
                "ahead": b.ahead,
                "behind": b.behind,
                "current": b.current,
                "checked_out_at": at.map(|w| text(&w.path, PATH_LIMIT)),
                "task_id": task_for_branch(&name, sessions),
            })
        })
        .collect();
    let remotes: Vec<Value> = read_remotes(&reader)?
        .into_iter()
        .map(|(name, url)| json!({"name":name,"url":url}))
        .collect();
    let commits = if status.head.is_some() {
        read_commits(&reader)?
    } else {
        vec![]
    };
    let mut reply = json!({
        "head": status.head,
        "branch": current.as_deref().map(|r| text(r, NAME_LIMIT)),
        "detached": status.detached,
        "upstream": upstream,
        "remotes": remotes,
        "dirty": status.dirty(),
        "commits": commits,
        "branches": branch_values,
        "branches_truncated": truncated,
        "remote_branches": remote_branch_count(&reader).ok(),
        "last_fetch": last_fetch(&reader),
        "operation": operation,
        "observed_at": crate::protocol::now(),
    });
    bound(&mut reply);
    Ok(reply)
}

/// Keeps a status reply under `REPLY_LIMIT`: branches go first (from the
/// least recent), then commits (from the oldest).
fn bound(reply: &mut Value) {
    let size = |v: &Value| serde_json::to_vec(v).map(|b| b.len()).unwrap_or(0);
    let mut total = size(reply);
    for key in ["branches", "commits"] {
        while total > REPLY_LIMIT {
            let Some(item) = reply[key].as_array_mut().and_then(|l| l.pop()) else {
                break;
            };
            // The item and its comma.
            total = total.saturating_sub(size(&item) + 1);
            let flag = if key == "branches" {
                "branches_truncated"
            } else {
                "commits_truncated"
            };
            if reply[flag] != json!(true) {
                reply[flag] = json!(true);
                total += flag.len() + 8;
            }
        }
    }
}

// Operations

#[derive(Debug, Clone, PartialEq)]
pub enum Kind {
    Fetch,
    Pull,
    Push,
    Switch(String),
}
impl Kind {
    pub fn name(&self) -> &'static str {
        match self {
            Kind::Fetch => "fetch",
            Kind::Pull => "pull",
            Kind::Push => "push",
            Kind::Switch(_) => "switch",
        }
    }
    /// Whether it changes the checkout's branch, files or the remote: such an
    /// operation never runs beside a merge.
    pub fn conflicts_with_merge(&self) -> bool {
        !matches!(self, Kind::Fetch)
    }
}

/// A refusal of `operate` (nothing ran).
pub fn refused(reason: &str, detail: impl Into<String>) -> Value {
    git_ops::refused(reason, detail)
}

/// What the user confirmed a pull or push against (`repository_operations_v2`):
/// the checked-out branch, its commit and its upstream's short name (`""`
/// for none: a push that publishes the branch). Each is checked when given;
/// a v1 request gives none.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Expected {
    pub branch: Option<String>,
    pub head: Option<String>,
    pub upstream: Option<String>,
}
impl Expected {
    fn is_empty(&self) -> bool {
        self.branch.is_none() && self.head.is_none() && self.upstream.is_none()
    }
}

/// An operation and what it was confirmed against, or a refusal.
pub type Parsed = std::result::Result<(Kind, Expected), Value>;

/// `project.repository.operate`'s parameters: the project, the operation and
/// what it was confirmed against, or a refusal (`not_confirmed`). Malformed
/// parameters are errors.
pub fn parse_operate(params: &Value) -> Result<(String, Parsed)> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Operate {
        id: String,
        operation: String,
        #[serde(default)]
        branch: Option<String>,
        #[serde(default)]
        confirmed: bool,
        #[serde(default)]
        expected_branch: Option<String>,
        #[serde(default)]
        expected_head: Option<String>,
        #[serde(default)]
        expected_upstream: Option<String>,
    }
    let p: Operate = serde_json::from_value(params.clone())?;
    crate::protocol::nonempty(&p.id, "project id", 128)?;
    let expected = Expected {
        branch: p.expected_branch,
        head: p.expected_head,
        upstream: p.expected_upstream,
    };
    if let Some(head) = &expected.head {
        if !(head.len() == 40 || head.len() == 64) || !head.bytes().all(|b| b.is_ascii_hexdigit()) {
            bail!("expected_head must be a full commit id");
        }
    }
    for name in [&expected.branch, &expected.upstream].into_iter().flatten() {
        if name.len() > NAME_LIMIT || name.chars().any(|c| c.is_control()) {
            bail!("expected names must be at most {NAME_LIMIT} bytes without control characters");
        }
    }
    if expected.branch.as_deref() == Some("") {
        bail!("expected_branch must name a branch");
    }
    if !expected.is_empty() && !matches!(p.operation.as_str(), "pull" | "push") {
        bail!("only pull and push take expected_branch, expected_head and expected_upstream");
    }
    let kind = match (p.operation.as_str(), p.branch) {
        ("fetch", None) => Kind::Fetch,
        ("pull", None) => Kind::Pull,
        ("push", None) => Kind::Push,
        ("switch", Some(branch)) => {
            if branch.is_empty()
                || branch.len() > NAME_LIMIT
                || branch.starts_with('-')
                || branch.chars().any(|c| c.is_control())
            {
                bail!("branch must name a local branch (at most {NAME_LIMIT} bytes)");
            }
            Kind::Switch(branch)
        }
        ("switch", None) => bail!("switch needs the branch to switch to"),
        ("fetch" | "pull" | "push", Some(_)) => {
            bail!("only switch takes a branch; fetch, pull and push use the current one")
        }
        (other, _) => bail!("unknown operation `{other}`; expected fetch, pull, push or switch"),
    };
    if matches!(kind, Kind::Push | Kind::Switch(_)) && !p.confirmed {
        return Ok((
            p.id,
            Err(refused(
                "not_confirmed",
                format!("Confirm the {}; nothing was changed", kind.name()),
            )),
        ));
    }
    Ok((p.id, Ok((kind, expected))))
}

/// The running or last operation of a project, shared between its worker
/// (which fills it) and the control loop (which reads it).
pub struct Record {
    pub operation_id: String,
    pub kind: Kind,
    pub state: &'static str,
    pub started_at: i64,
    pub finished_at: Option<i64>,
    pub exit_code: Option<i32>,
    pub reason: Option<String>,
    pub detail: Option<String>,
    pub command: Option<String>,
    pub changed: Option<Value>,
    /// Paths a refusal or failure names (files that would be overwritten,
    /// files an interrupted update left).
    pub paths: Vec<String>,
    /// False once the operation updates the checkout's files (a pull's merge,
    /// a switch): from then on cancelling would leave it half-updated, so
    /// `project.repository.cancel` no longer stops it.
    pub cancellable: bool,
    pub output: Arc<Mutex<Tail>>,
}
impl Record {
    pub fn new(kind: Kind) -> Self {
        Self {
            operation_id: uuid::Uuid::new_v4().to_string(),
            kind,
            state: "running",
            started_at: crate::protocol::now(),
            finished_at: None,
            exit_code: None,
            reason: None,
            detail: None,
            command: None,
            changed: None,
            paths: vec![],
            cancellable: true,
            output: Arc::new(Mutex::new(Tail::default())),
        }
    }
    /// `project.repository.operation`'s reply; `brief` leaves out the output
    /// (the status reply's `operation`).
    pub fn to_json(&self, brief: bool) -> Value {
        let mut value = json!({
            "operation_id": self.operation_id,
            "operation": self.kind.name(),
            "state": self.state,
            "started_at": self.started_at,
            "finished_at": self.finished_at,
            "exit_code": self.exit_code,
            "command": self.command,
            "reason": self.reason,
            "detail": self.detail,
            "changed": self.changed,
            "cancellable": self.state == "running" && self.cancellable,
        });
        if !self.paths.is_empty() {
            value["paths"] = json!(self.paths);
        }
        if let Kind::Switch(branch) = &self.kind {
            value["branch"] = json!(branch);
        }
        if !brief {
            let (output, truncated) = self.output.lock().unwrap_or_else(|e| e.into_inner()).text();
            value["output"] = json!(output);
            value["output_truncated"] = json!(truncated);
        }
        value
    }
}

/// One operation handed to its worker.
pub struct Job {
    pub root: PathBuf,
    pub common: PathBuf,
    /// The project, and the folder (`<data>/repository-operations`) holding
    /// its update marker and the update step's output.
    pub project: String,
    pub data: PathBuf,
    pub record: Arc<Mutex<Record>>,
    /// Set by `project.repository.cancel` (only while the record is
    /// `cancellable`; see `cancel`) and at shutdown.
    pub cancel: Arc<AtomicBool>,
    /// What a pull or push was confirmed against.
    pub expected: Expected,
}

/// `project.repository.cancel`: stops the operation unless it is updating the
/// checkout's files. Whether it was asked to stop.
pub fn cancel(record: &Mutex<Record>, flag: &AtomicBool) -> bool {
    let record = lock(record);
    let cancellable = record.state == "running" && record.cancellable;
    if cancellable {
        flag.store(true, Ordering::SeqCst);
    }
    cancellable
}

/// Enters the step that updates the checkout's files: false when the
/// operation was cancelled first (nothing was changed yet). The flag is read
/// under the record's lock, as `cancel` sets it.
fn begin_update(job: &Job) -> bool {
    let mut record = lock(&job.record);
    if job.cancel.load(Ordering::SeqCst) {
        return false;
    }
    record.cancellable = false;
    true
}

/// How an operation ended.
struct Outcome {
    state: &'static str,
    reason: Option<String>,
    detail: Option<String>,
    changed: Value,
    paths: Vec<String>,
}
impl Outcome {
    fn new(state: &'static str, reason: &str, detail: impl Into<String>, changed: Value) -> Self {
        Self {
            state,
            reason: (!reason.is_empty()).then(|| reason.to_owned()),
            detail: Some(detail.into()).filter(|d: &String| !d.is_empty()),
            changed,
            paths: vec![],
        }
    }
}

/// What was read before an operation: the checkout's state.
struct Before {
    status: Status,
    branch: Option<Branch>,
    remotes: Vec<String>,
    /// Add `-o BatchMode=yes` to ssh: none of `GIT_SSH_COMMAND`, `GIT_SSH`
    /// and `core.sshCommand` is the user's.
    batch_ssh: bool,
}

/// Runs an operation. `started` gets `operate`'s reply as soon as the checks
/// before Git runs are done (`started`, or `refused`); the record then follows
/// the operation to its end.
pub fn run(job: Job, started: impl FnOnce(Result<Value>)) {
    let kind = lock(&job.record).kind.clone();
    let prepared = prepare(&job, &kind);
    let (reader, before, plan) = match prepared {
        Ok(Ok(found)) => found,
        Ok(Err(refusal)) => {
            let mut outcome = Outcome::new(
                "refused",
                refusal["reason"].as_str().unwrap_or("refused"),
                refusal["detail"].as_str().unwrap_or_default(),
                Value::Null,
            );
            outcome.paths = refusal["paths"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|p| p.as_str().map(str::to_owned))
                .collect();
            finish(&job.record, outcome, None);
            started(Ok(refusal));
            return;
        }
        Err(error) => {
            finish(
                &job.record,
                Outcome::new("failed", "git_failed", format!("{error:#}"), Value::Null),
                None,
            );
            started(Err(error));
            return;
        }
    };
    // The reply goes on a bounded channel the control loop drains; the
    // record's lock (which the control loop takes) is never held meanwhile.
    let operation_id = {
        let mut record = lock(&job.record);
        record.command = Some(plan.clone());
        record.operation_id.clone()
    };
    started(Ok(
        json!({"result":"started","operation_id":operation_id,"command":plan}),
    ));
    let mut exit_code = None;
    let outcome = operate(&job, &kind, &reader, &before, &mut exit_code).unwrap_or_else(|error| {
        let state = if job.cancel.load(Ordering::SeqCst) {
            "cancelled"
        } else {
            "failed"
        };
        let reason = if state == "cancelled" {
            "cancelled"
        } else {
            "git_failed"
        };
        Outcome::new(state, reason, format!("{error:#}"), Value::Null)
    });
    finish(&job.record, outcome, exit_code);
    settle(&job);
}

/// After an operation's outcome is recorded: its update marker (if the update
/// step began) goes once the update succeeded; otherwise the record is kept
/// in it, so a failure (an interrupted update above all) is still reported
/// after a restart, until the project's next operation.
fn settle(job: &Job) {
    let path = marker_path(&job.data, &job.project);
    let Some(mut marker) = read_marker(&path) else {
        return;
    };
    let record = lock(&job.record);
    if record.state == "succeeded" {
        let _ = std::fs::remove_file(&path);
    } else {
        marker.report = Some(record.to_json(true));
        drop(record);
        let _ = write_marker(&path, &marker);
    }
}

fn lock(record: &Mutex<Record>) -> std::sync::MutexGuard<'_, Record> {
    record.lock().unwrap_or_else(|e| e.into_inner())
}

fn finish(record: &Mutex<Record>, outcome: Outcome, exit_code: Option<i32>) {
    let mut record = lock(record);
    record.state = outcome.state;
    record.reason = outcome.reason;
    record.detail = outcome.detail;
    record.changed = (!outcome.changed.is_null()).then_some(outcome.changed);
    record.paths = outcome.paths;
    record.exit_code = exit_code;
    record.finished_at = Some(crate::protocol::now());
}

/// The remote fetch and pull use: the upstream's, else `origin`.
fn fetch_remote(before: &Before) -> Option<Vec<u8>> {
    match before.branch.as_ref().and_then(|b| b.remote.clone()) {
        Some(remote) if remote != b"." => Some(remote),
        _ => before
            .remotes
            .iter()
            .any(|r| r == "origin")
            .then(|| b"origin".to_vec()),
    }
}

fn display(raw: &[u8]) -> String {
    String::from_utf8_lossy(raw).into_owned()
}

/// Reads the checkout and checks the operation can run: the reader, what was
/// read, and the command to show; or a refusal.
fn prepare(
    job: &Job,
    kind: &Kind,
) -> Result<std::result::Result<(GitReader, Before, String), Value>> {
    if !job.root.is_dir() {
        return Ok(Err(refused(
            "repository_unavailable",
            "The project's folder no longer exists",
        )));
    }
    let reader = GitReader::until(&job.root, Instant::now() + Duration::from_secs(30))?;
    review::verify_identity(&reader, &job.common)
        .context("The project's folder is no longer the repository Noon added")?;
    let status = read_status(&reader)?;
    let branch = match &status.branch {
        Some(raw) => branch_named(&reader, raw, false)?,
        None => None,
    };
    let remotes = read_remotes(&reader)?
        .into_iter()
        .map(|(name, _)| name)
        .collect();
    let configured = |key: &str| -> Result<bool> {
        let (unset, output, _) = reader.status_bytes(&["config", "--get", key], 4096)?;
        Ok(!unset && !output.trim_ascii().is_empty())
    };
    let batch_ssh = git_ops::user_variable("GIT_SSH_COMMAND").is_none()
        && git_ops::user_variable("GIT_SSH").is_none()
        && !configured("core.sshCommand")?;
    let before = Before {
        status,
        branch,
        remotes,
        batch_ssh,
    };
    let refuse = |reason: &str, detail: &str| Ok(Err(refused(reason, detail)));
    let current = before.status.branch.as_deref().map(display);
    if let Some(refusal) = unexpected(&job.expected, &before) {
        return Ok(Err(refusal));
    }
    let plan = match kind {
        Kind::Fetch => match fetch_remote(&before) {
            Some(remote) => format!("git fetch --prune {}", display(&remote)),
            None => {
                return refuse(
                    "no_remote",
                    "This branch has no upstream and the repository has no remote named origin; add a remote in Terminal first",
                )
            }
        },
        Kind::Pull | Kind::Push if before.status.detached => {
            return refuse(
                "detached",
                "No branch is checked out (detached HEAD); switch to a branch first",
            )
        }
        Kind::Pull | Kind::Push if before.status.head.is_none() => {
            return refuse("no_commits", "This branch has no commits yet")
        }
        Kind::Pull => {
            let Some(branch) = before.branch.as_ref().filter(|b| b.upstream_ref.is_some()) else {
                return refuse(
                    "no_upstream",
                    "This branch has no upstream to pull from; push it first, or set one in Terminal",
                );
            };
            if before.status.tracked_changes() {
                return refuse(
                    "dirty",
                    "The project has uncommitted changes; commit or discard them before pulling",
                );
            }
            if let Some(lock) = git_ops::index_lock(&reader)? {
                return Ok(Err(git_ops::index_locked(&lock)));
            }
            let upstream = branch.upstream_short().unwrap_or_default();
            match branch.remote.as_deref() {
                Some(b".") | None => format!("git merge --ff-only {upstream}"),
                Some(remote) => format!(
                    "git fetch --prune {} && git merge --ff-only {upstream}",
                    display(remote)
                ),
            }
        }
        Kind::Push => {
            let branch = current.clone().unwrap_or_default();
            match before.branch.as_ref().filter(|b| b.upstream_ref.is_some()) {
                Some(b) => match (b.remote.as_deref(), b.remote_ref.as_deref()) {
                    (Some(b"."), _) => {
                        return refuse(
                            "no_remote",
                            "This branch's upstream is another local branch; Noon pushes only to a remote",
                        )
                    }
                    (Some(remote), Some(remote_ref)) => format!(
                        "git push {} {}:{}",
                        display(remote),
                        job.expected
                            .head
                            .clone()
                            .unwrap_or_else(|| format!("refs/heads/{branch}")),
                        display(remote_ref)
                    ),
                    _ => {
                        return refuse(
                            "no_upstream",
                            "This branch's upstream can't be read; check it with git status in Terminal",
                        )
                    }
                },
                None if before.remotes.iter().any(|r| r == "origin") => match &job.expected.head {
                    Some(head) => format!(
                        "git push origin {head}:refs/heads/{branch}, then set origin/{branch} as its upstream"
                    ),
                    None => format!("git push --set-upstream origin {branch}"),
                },
                None => {
                    return refuse(
                        "no_remote",
                        "This branch has no upstream and the repository has no remote named origin; add a remote in Terminal first",
                    )
                }
            }
        }
        Kind::Switch(target) => {
            if current.as_deref() == Some(target.as_str()) {
                return refuse("already_current", "That branch is already checked out");
            }
            if before.status.tracked_changes() {
                return refuse(
                    "dirty",
                    "The project has uncommitted changes; commit or discard them before switching branches",
                );
            }
            if branch_named(&reader, target.as_bytes(), false)?.is_none() {
                return refuse(
                    "branch_not_found",
                    "No local branch has exactly that name; Noon switches only to existing local branches",
                );
            }
            let mut full = b"refs/heads/".to_vec();
            full.extend_from_slice(target.as_bytes());
            let worktrees = read_worktrees(&reader)?;
            if let Some(elsewhere) = checkouts(&worktrees)
                .get(&full)
                .filter(|w| !same_path(&w.path, &reader.root))
            {
                let path = text(&elsewhere.path, PATH_LIMIT);
                let mut refusal = refused(
                    "checked_out_elsewhere",
                    format!(
                        "That branch is checked out in another worktree ({path}){}; Git allows a branch in one worktree at a time",
                        if elsewhere.prunable {
                            ", whose folder is missing: run git worktree prune in Terminal"
                        } else {
                            ""
                        }
                    ),
                );
                refusal["path"] = json!(path);
                return Ok(Err(refusal));
            }
            if let Some(lock) = git_ops::index_lock(&reader)? {
                return Ok(Err(git_ops::index_locked(&lock)));
            }
            if let (Some(head), Some(to)) = (
                before.status.head.as_deref(),
                branch_named(&reader, target.as_bytes(), false)?,
            ) {
                let paths = overwritten(&reader, head, &to.sha)?;
                if !paths.is_empty() {
                    let outcome = would_overwrite(paths, Value::Null);
                    let mut refusal =
                        refused("would_overwrite", outcome.detail.unwrap_or_default());
                    refusal["paths"] = json!(outcome.paths);
                    return Ok(Err(refusal));
                }
            }
            format!("git switch {target}")
        }
    };
    Ok(Ok((reader, before, plan)))
}

/// A refusal when the checkout no longer matches what the pull or push was
/// confirmed against: another branch (`branch_changed`), another commit on it
/// (`head_moved`), or another upstream (`upstream_changed`). Nothing ran.
fn unexpected(expected: &Expected, before: &Before) -> Option<Value> {
    let short = |sha: &str| sha.chars().take(7).collect::<String>();
    let current = if before.status.detached {
        None
    } else {
        before.status.branch.as_deref().map(display)
    };
    if let Some(branch) = &expected.branch {
        if current.as_deref() != Some(branch.as_str()) {
            return Some(refused(
                "branch_changed",
                format!(
                    "The project now has {} checked out, not {branch} as confirmed; nothing was changed. Look again, then confirm",
                    current.as_deref().unwrap_or("no branch (detached HEAD)")
                ),
            ));
        }
    }
    if let Some(head) = &expected.head {
        if before.status.head.as_deref() != Some(head.as_str()) {
            return Some(refused(
                "head_moved",
                format!(
                    "{} is now at {}, not {} as confirmed; nothing was changed. Look again, then confirm",
                    current.as_deref().unwrap_or("HEAD"),
                    before.status.head.as_deref().map(short).unwrap_or_else(|| "no commit".into()),
                    short(head)
                ),
            ));
        }
    }
    if let Some(upstream) = &expected.upstream {
        let now = before
            .branch
            .as_ref()
            .and_then(|b| b.upstream_short())
            .unwrap_or_default();
        if &now != upstream {
            let name = |u: &str| {
                if u.is_empty() {
                    "none".to_owned()
                } else {
                    u.to_owned()
                }
            };
            return Some(refused(
                "upstream_changed",
                format!(
                    "The branch's upstream is now {}, not {} as confirmed; nothing was changed. Look again, then confirm",
                    name(&now),
                    name(upstream)
                ),
            ));
        }
    }
    None
}

/// The user's Git for an operation: `git_ops::user_git` (their config, hooks,
/// credential helpers and login environment, no terminal prompt), and no
/// password or passphrase window: `GIT_ASKPASS` is empty (so neither
/// `core.askPass` nor `SSH_ASKPASS` is asked), `SSH_ASKPASS` is removed and
/// `SSH_ASKPASS_REQUIRE=never`; ssh runs in batch mode unless the user set
/// their own ssh command.
fn network_git(root: &Path, batch_ssh: bool) -> Command {
    let mut command = git_ops::user_git(root);
    command
        .env("GIT_ASKPASS", "")
        .env_remove("SSH_ASKPASS")
        .env("SSH_ASKPASS_REQUIRE", "never");
    if batch_ssh {
        command.env("GIT_SSH_COMMAND", "ssh -o BatchMode=yes");
    }
    command
}

/// Why a failed command failed, from its output.
fn classify(output: &str) -> (&'static str, &'static str) {
    let has = |needles: &[&str]| needles.iter().any(|n| output.contains(n));
    if has(&[
        "terminal prompts disabled",
        "could not read Username",
        "could not read Password",
        "Authentication failed",
        "Permission denied (publickey",
        "Permission denied (keyboard-interactive",
        "Permission denied (password",
        "Host key verification failed",
        "Invalid username or password",
        "HTTP Basic: Access denied",
    ]) {
        return (
            "auth_failed",
            "The remote needs credentials Noon can't ask for. Set up a credential helper (such as the macOS keychain) or an SSH key in ssh-agent, check that git fetch works in Terminal, then try again",
        );
    }
    if has(&["[rejected]", "(non-fast-forward)", "(fetch first)"]) {
        return (
            "rejected",
            "The remote has commits this branch doesn't have, so it refused the push. Pull first (or merge in Terminal); Noon never force-pushes",
        );
    }
    if has(&["[remote rejected]"]) {
        return (
            "remote_rejected",
            "The remote refused the push (a protected branch or a server hook); see its output",
        );
    }
    if has(&["would be overwritten", "would lose untracked files"]) {
        return (
            "would_overwrite",
            "Git stopped because files in the project would be overwritten; nothing was changed. See its output",
        );
    }
    if has(&[
        "Could not resolve host",
        "Failed to connect",
        "Couldn't connect to server",
        "Connection refused",
        "Network is unreachable",
        "Operation timed out",
        "Connection timed out",
        "Could not read from remote repository",
        "unable to access",
        "does not appear to be a git repository",
    ]) {
        return (
            "remote_unreachable",
            "Git couldn't reach the remote; check the network and the remote's address",
        );
    }
    ("git_failed", "Git failed; see its output")
}

/// The reply for a command that didn't succeed.
fn unsuccessful(ran: &git_ops::Ran, limit: Duration, changed: Value) -> Outcome {
    if ran.timed_out {
        return Outcome::new(
            "failed",
            "timeout",
            format!(
                "Git didn't finish within {} seconds and was stopped",
                limit.as_secs()
            ),
            changed,
        );
    }
    if ran.cancelled {
        return Outcome::new("cancelled", "cancelled", "Stopped on request", changed);
    }
    let (reason, detail) = classify(&ran.output);
    Outcome::new("failed", reason, detail, changed)
}

/// Written before an update step (a pull's merge, a switch) starts and kept
/// until its outcome is known, so a runtime that exits meanwhile (Git goes on
/// and finishes, or is stopped) can say what happened when it starts again.
#[derive(Serialize, Deserialize, Clone)]
pub struct Marker {
    pub project_id: String,
    pub operation_id: String,
    pub operation: String,
    /// The switch's branch.
    pub branch: Option<String>,
    pub command: Option<String>,
    pub started_at: i64,
    /// When the update step started (Unix ms) and its deadline.
    pub step_started_at: i64,
    pub deadline_ms: u64,
    /// The commit the update moves HEAD to.
    pub target: String,
    pub head_before: String,
    /// Untracked files before the step, base64 of their raw paths.
    pub untracked_before: Vec<String>,
    /// The outcome once known, when it wasn't a success.
    #[serde(default)]
    pub report: Option<Value>,
}

/// The folder holding update markers and update output, under the data folder.
pub fn markers_folder(data: &Path) -> PathBuf {
    data.join("repository-operations")
}

fn file_stem(project: &str) -> String {
    if !project.is_empty()
        && project.len() <= 128
        && project
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        project.to_owned()
    } else {
        use sha2::{Digest, Sha256};
        format!("{:x}", Sha256::digest(project.as_bytes()))
    }
}

pub fn marker_path(folder: &Path, project: &str) -> PathBuf {
    folder.join(format!("{}.json", file_stem(project)))
}

pub fn log_path(folder: &Path, project: &str) -> PathBuf {
    folder.join(format!("{}.log", file_stem(project)))
}

pub fn read_marker(path: &Path) -> Option<Marker> {
    serde_json::from_slice(&std::fs::read(path).ok()?).ok()
}

/// Writes the marker whole (a temporary file renamed over it), 0600, in a
/// 0700 folder.
fn write_marker(path: &Path, marker: &Marker) -> Result<()> {
    use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
    let folder = path.parent().context("marker folder")?;
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(folder)?;
    let temporary = path.with_extension("json.tmp");
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&temporary)?;
    std::io::Write::write_all(&mut file, &serde_json::to_vec(marker)?)?;
    file.sync_all()?;
    std::fs::rename(&temporary, path)?;
    Ok(())
}

/// Forgets a project's marker and update output (its next operation starts).
pub fn forget(folder: &Path, project: &str) {
    let _ = std::fs::remove_file(marker_path(folder, project));
    let _ = std::fs::remove_file(log_path(folder, project));
}

/// The last `OUTPUT_LIMIT` bytes of a project's update output.
fn log_tail(folder: &Path, project: &str) -> Tail {
    let mut tail = Tail::default();
    if let Ok(bytes) = std::fs::read(log_path(folder, project)) {
        tail.note(&String::from_utf8_lossy(&bytes));
    }
    tail
}

fn state_name(state: &str) -> &'static str {
    match state {
        "succeeded" => "succeeded",
        "cancelled" => "cancelled",
        "refused" => "refused",
        _ => "failed",
    }
}

fn kind_of(operation: &str, branch: Option<String>) -> Kind {
    match (operation, branch) {
        ("switch", Some(branch)) => Kind::Switch(branch),
        ("fetch", _) => Kind::Fetch,
        ("push", _) => Kind::Push,
        _ => Kind::Pull,
    }
}

/// A record for a marker found when the runtime starts: its stored outcome,
/// or, while the update's outcome is unknown, `running` until `recover`
/// finds it out.
pub fn record_from_marker(folder: &Path, marker: &Marker) -> Record {
    let mut record = Record::new(kind_of(&marker.operation, marker.branch.clone()));
    record.operation_id = marker.operation_id.clone();
    record.started_at = marker.started_at;
    record.command = marker.command.clone();
    record.cancellable = false;
    record.output = Arc::new(Mutex::new(log_tail(folder, &marker.project_id)));
    if let Some(report) = &marker.report {
        record.state = state_name(report["state"].as_str().unwrap_or("failed"));
        record.finished_at = report["finished_at"].as_i64();
        record.exit_code = report["exit_code"].as_i64().map(|c| c as i32);
        record.reason = report["reason"].as_str().map(str::to_owned);
        record.detail = report["detail"].as_str().map(str::to_owned);
        record.changed = Some(report["changed"].clone()).filter(|c| !c.is_null());
        record.paths = report["paths"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|p| p.as_str().map(str::to_owned))
            .collect();
    }
    record
}

/// For a marker without an outcome, found when the runtime starts: waits while
/// Git (left running by the previous runtime) still holds the index lock,
/// showing `running_detached`, then reads the checkout and records the
/// outcome: `succeeded` if the update completed, `failed`/`interrupted_update`
/// if it was left partly done, `cancelled` if nothing changed.
pub fn recover(job: Job, marker: Marker) {
    let limit = marker.step_started_at + marker.deadline_ms as i64 + 60_000;
    loop {
        if job.cancel.load(Ordering::SeqCst) {
            // Shutting down: the marker stays for the next start.
            return;
        }
        let locked = GitReader::until(&job.root, Instant::now() + Duration::from_secs(10))
            .and_then(|reader| git_ops::index_lock(&reader))
            .ok()
            .flatten()
            .is_some();
        if !locked || crate::protocol::now() > limit {
            break;
        }
        {
            let mut record = lock(&job.record);
            record.state = "running_detached";
            record.detail =
                Some("Git is finishing the update it started before Noon quit; wait for it".into());
        }
        std::thread::sleep(Duration::from_millis(250));
    }
    let outcome = evaluate_marker(&job.root, &marker).unwrap_or_else(|error| {
        Outcome::new("failed", "git_failed", format!("{error:#}"), Value::Null)
    });
    lock(&job.record).output = Arc::new(Mutex::new(log_tail(&job.data, &marker.project_id)));
    finish(&job.record, outcome, None);
    settle(&job);
}

fn evaluate_marker(root: &Path, marker: &Marker) -> Result<Outcome> {
    use base64::Engine;
    let reader = GitReader::until(root, Instant::now() + Duration::from_secs(30))?;
    let head = resolve(&reader, b"HEAD")?;
    let changed = json!({
        "head_before": marker.head_before,
        "head_after": head,
    });
    let (complete, finish) = match &marker.branch {
        Some(branch) if marker.operation == "switch" => {
            let on_branch = reader
                .text(&["symbolic-ref", "-q", "HEAD"])
                .is_ok_and(|h| h == format!("refs/heads/{branch}"));
            (
                on_branch && head.as_deref() == Some(marker.target.as_str()),
                format!("git switch {branch}"),
            )
        }
        _ => (
            head.as_deref() == Some(marker.target.as_str()),
            format!("git merge --ff-only {}", marker.target),
        ),
    };
    if complete {
        return Ok(Outcome::new(
            "succeeded",
            "finished_after_restart",
            "Noon quit during the update; Git finished it",
            changed,
        ));
    }
    // HEAD moved somewhere the update never goes (a commit or reset in
    // Terminal since): whatever the working tree holds now is not the
    // update's to explain, so say that first.
    if head.as_deref() != Some(marker.head_before.as_str())
        && head.as_deref() != Some(marker.target.as_str())
    {
        return Ok(Outcome::new(
            "failed",
            "unexpected_head",
            "Noon quit during the update and HEAD has since moved elsewhere; check the project's history before changing anything",
            changed,
        ));
    }
    let before: HashSet<Vec<u8>> = marker
        .untracked_before
        .iter()
        .filter_map(|p| base64::engine::general_purpose::STANDARD.decode(p).ok())
        .collect();
    if let Some(outcome) = interrupted_update(root, &before, &finish, &changed, true)? {
        return Ok(outcome);
    }
    if head.as_deref() == Some(marker.head_before.as_str()) {
        return Ok(Outcome::new(
            "cancelled",
            "cancelled",
            "Noon quit before the update ran; nothing was changed",
            changed,
        ));
    }
    Ok(Outcome::new(
        "failed",
        "unexpected_head",
        "Noon quit during the update and HEAD has since moved elsewhere; check the project's history before changing anything",
        changed,
    ))
}

/// Writes the update marker, then enters the update step (`begin_update`):
/// false when cancelled first (the marker is removed again).
fn begin_marked_update(
    job: &Job,
    target: &str,
    head_before: &str,
    untracked_before: &HashSet<Vec<u8>>,
    limit: Duration,
) -> Result<bool> {
    use base64::Engine;
    let path = marker_path(&job.data, &job.project);
    let marker = {
        let record = lock(&job.record);
        Marker {
            project_id: job.project.clone(),
            operation_id: record.operation_id.clone(),
            operation: record.kind.name().into(),
            branch: match &record.kind {
                Kind::Switch(branch) => Some(branch.clone()),
                _ => None,
            },
            command: record.command.clone(),
            started_at: record.started_at,
            step_started_at: crate::protocol::now(),
            deadline_ms: limit.as_millis() as u64,
            target: target.to_owned(),
            head_before: head_before.to_owned(),
            untracked_before: untracked_before
                .iter()
                .map(|p| base64::engine::general_purpose::STANDARD.encode(p))
                .collect(),
            report: None,
        }
    };
    write_marker(&path, &marker).context("could not record the update before starting it")?;
    if !begin_update(job) {
        let _ = std::fs::remove_file(&path);
        return Ok(false);
    }
    Ok(true)
}

/// Untracked or ignored files the step from `from` to `to` would write over,
/// or ignored folders (and their contents) it would replace with a file:
/// Git overwrites ignored files unless told not to (`--no-overwrite-ignore`,
/// passed as well), and an ignored `.env` was never stored anywhere. The
/// merge preflight's check (F1), with its case-insensitive lookup.
fn overwritten(reader: &GitReader, from: &str, to: &str) -> Result<Vec<String>> {
    Ok(crate::integration::untracked_in_target(
        reader,
        &reader.root,
        from,
        to,
        Instant::now() + Duration::from_secs(30),
    )?
    .iter()
    .map(|p| text(p, PATH_LIMIT))
    .collect())
}

fn would_overwrite(paths: Vec<String>, changed: Value) -> Outcome {
    let mut outcome = Outcome::new(
        "refused",
        "would_overwrite",
        format!(
            "Untracked or ignored files would be overwritten or removed: {}. Move them aside first; nothing was changed",
            paths.join(", ")
        ),
        changed,
    );
    outcome.paths = paths;
    outcome
}

/// Untracked (not ignored) files, at most `UNTRACKED` of them.
fn untracked_paths(reader: &GitReader) -> Result<HashSet<Vec<u8>>> {
    let mut paths = HashSet::new();
    reader.records(
        &["ls-files", "-z", "--others", "--exclude-standard"],
        None,
        64 * 1024,
        READ_SECONDS,
        &mut |record| {
            paths.insert(record.to_vec());
            (paths.len() as u64) < UNTRACKED
        },
    )?;
    Ok(paths)
}

/// After an update step (a pull's merge, a switch) that didn't finish: if it
/// left the checkout partly updated (tracked changes, or new untracked files,
/// on a tree that was clean of tracked changes before), the outcome saying so
/// and how to finish.
/// `after_restart`: the checkout was found this way by a later runtime, so
/// edits made in it since (in Terminal, by an editor) may be among the
/// changes; the detail asks the user to check before restoring anything.
fn interrupted_update(
    root: &Path,
    untracked_before: &HashSet<Vec<u8>>,
    finish: &str,
    changed: &Value,
    after_restart: bool,
) -> Result<Option<Outcome>> {
    let reader = GitReader::until(root, Instant::now() + Duration::from_secs(30))?;
    let status = read_status(&reader)?;
    let mut new: Vec<String> = untracked_paths(&reader)?
        .difference(untracked_before)
        .map(|p| text(p, PATH_LIMIT))
        .collect();
    new.sort();
    if !status.tracked_changes() && new.is_empty() {
        return Ok(None);
    }
    let shown = new.iter().take(20).cloned().collect::<Vec<_>>().join(", ");
    let tracked = status.staged + status.unstaged + status.unmerged;
    let found = format!(
        "{tracked} tracked file{} differ from HEAD{}",
        if tracked == 1 { "" } else { "s" },
        if new.is_empty() {
            String::new()
        } else {
            format!(
                " and {} new file{} appeared ({shown}{})",
                new.len(),
                if new.len() == 1 { "" } else { "s" },
                if new.len() > 20 { ", …" } else { "" }
            )
        },
    );
    let detail = if after_restart {
        format!(
            "Noon quit during the update and Git didn't finish it, so the checkout may be partly updated: {found}. Edits made in the folder since Noon quit can be among them: check in Terminal (`git status`) which changes came from the update before restoring anything. To finish the update, move {} aside and run `{finish}` in Terminal.",
            if new.is_empty() { "nothing" } else { "the new files the update wrote" },
        )
    } else {
        format!(
            "The update was stopped partway and the checkout was left partly updated: {found}. To finish it, move {} aside and run `{finish}` in Terminal; to go back instead, run `git restore --staged --worktree :/` and remove {}.",
            if new.is_empty() { "nothing" } else { "the new files" },
            if new.is_empty() { "nothing more" } else { "the new files" },
        )
    };
    let mut outcome = Outcome::new("failed", "interrupted_update", detail, changed.clone());
    outcome.paths = new.into_iter().take(200).collect();
    Ok(Some(outcome))
}

fn operate(
    job: &Job,
    kind: &Kind,
    reader: &GitReader,
    before: &Before,
    exit_code: &mut Option<i32>,
) -> Result<Outcome> {
    let tail = Arc::clone(&lock(&job.record).output);
    let root = reader.root.clone();
    // The update step's own flag, never set: once it starts, Git finishes it
    // (or its deadline stops it), so the checkout isn't left half-updated.
    let never = AtomicBool::new(false);
    // Its output goes to a file, not a pipe: a pipe would close with the
    // runtime and stop Git (SIGPIPE) halfway through updating the files.
    let update_log = log_path(&job.data, &job.project);
    let run = |args: Vec<&OsStr>,
               limit: Duration,
               exit: &mut Option<i32>,
               updating: bool|
     -> Result<git_ops::Ran> {
        let heading = format!(
            "$ git {}\n",
            args.iter()
                .map(|a| a.to_string_lossy())
                .collect::<Vec<_>>()
                .join(" ")
        );
        tail.lock()
            .unwrap_or_else(|e| e.into_inner())
            .note(&heading);
        if updating {
            // The heading goes in the update's output file too, so a later
            // runtime shows it.
            use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
            let _ = std::fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(&job.data);
            let mut log = std::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .mode(0o600)
                .open(&update_log)?;
            std::io::Write::write_all(&mut log, heading.as_bytes())?;
        }
        let mut command = network_git(&root, before.batch_ssh);
        command.args(args);
        let ran = git_ops::execute_into(
            command,
            limit,
            if updating { &never } else { &job.cancel },
            git_ops::STOP,
            Arc::clone(&tail),
            updating.then_some(update_log.as_path()),
        )?;
        *exit = ran.status.and_then(|s| s.code());
        Ok(ran)
    };
    let tracking = |reader: &GitReader| -> Result<Option<String>> {
        let branch = match &before.status.branch {
            Some(raw) => branch_named(reader, raw, false)?,
            None => None,
        };
        match branch.and_then(|b| b.upstream_ref) {
            Some(upstream) => resolve(reader, &upstream),
            None => Ok(None),
        }
    };
    let head_before = before.status.head.clone();
    let upstream_before = tracking(reader)?;
    let after = || GitReader::until(&root, Instant::now() + Duration::from_secs(30));
    let changes = |reader: &GitReader| -> Result<Value> {
        Ok(json!({
            "head_before": head_before,
            "head_after": resolve(reader, b"HEAD")?,
            "upstream_before": upstream_before,
            "upstream_after": tracking(reader)?,
        }))
    };
    let network = deadline(NETWORK_DEADLINE);
    match kind {
        Kind::Fetch => {
            let remote = fetch_remote(before).context("no remote")?;
            let ran = run(
                vec![
                    OsStr::new("fetch"),
                    OsStr::new("--prune"),
                    OsStr::from_bytes(&remote),
                ],
                network,
                exit_code,
                false,
            )?;
            let changed = changes(&after()?)?;
            if ran.success() {
                Ok(Outcome::new("succeeded", "", "", changed))
            } else {
                Ok(unsuccessful(&ran, network, changed))
            }
        }
        Kind::Pull => {
            let branch = before.branch.as_ref().context("no branch")?;
            let upstream_ref = branch.upstream_ref.as_ref().context("no upstream")?;
            if let Some(remote) = branch.remote.as_deref().filter(|r| *r != b".") {
                let ran = run(
                    vec![
                        OsStr::new("fetch"),
                        OsStr::new("--prune"),
                        OsStr::from_bytes(remote),
                    ],
                    network,
                    exit_code,
                    false,
                )?;
                if !ran.success() {
                    return Ok(unsuccessful(&ran, network, changes(&after()?)?));
                }
            }
            let reader = after()?;
            let now = read_status(&reader)?;
            if now.branch != before.status.branch {
                return Ok(Outcome::new(
                    "refused",
                    "branch_changed",
                    "Another branch was checked out during the fetch; nothing was merged",
                    changes(&reader)?,
                ));
            }
            if now.tracked_changes() {
                return Ok(Outcome::new(
                    "refused",
                    "dirty",
                    "The project got uncommitted changes during the fetch; commit or discard them, then pull again",
                    changes(&reader)?,
                ));
            }
            let head = resolve(&reader, b"HEAD")?.context("HEAD can't be read")?;
            if let Some(expected) = job.expected.head.as_deref().filter(|e| *e != head) {
                return Ok(Outcome::new(
                    "refused",
                    "head_moved",
                    format!(
                        "The branch moved during the fetch (it was at {} when you confirmed); nothing was merged",
                        &expected[..7]
                    ),
                    changes(&reader)?,
                ));
            }
            let Some(target) = resolve(&reader, upstream_ref)? else {
                return Ok(Outcome::new(
                    "failed",
                    "upstream_gone",
                    "The upstream branch no longer exists on the remote; nothing was changed",
                    changes(&reader)?,
                ));
            };
            if is_ancestor(&reader, &target, &head)? {
                let mut tail = tail.lock().unwrap_or_else(|e| e.into_inner());
                tail.note("Already up to date.\n");
                drop(tail);
                return Ok(Outcome::new("succeeded", "", "", changes(&reader)?));
            }
            if !is_ancestor(&reader, &head, &target)? {
                return Ok(Outcome::new(
                    "failed",
                    "diverged",
                    "This branch and its upstream both have new commits. Noon only fast-forwards; merge or rebase in Terminal. Nothing was changed",
                    changes(&reader)?,
                ));
            }
            let paths = overwritten(&reader, &head, &target)?;
            if !paths.is_empty() {
                return Ok(would_overwrite(paths, changes(&reader)?));
            }
            let untracked_before = untracked_paths(&reader)?;
            if !begin_marked_update(job, &target, &head, &untracked_before, network)? {
                return Ok(Outcome::new(
                    "cancelled",
                    "cancelled",
                    "Stopped on request after the fetch; the checkout's files weren't changed",
                    changes(&reader)?,
                ));
            }
            let ran = run(
                vec![
                    OsStr::new("merge"),
                    OsStr::new("--ff-only"),
                    OsStr::new("--no-autostash"),
                    OsStr::new("--no-edit"),
                    OsStr::new("--no-progress"),
                    OsStr::new("--no-overwrite-ignore"),
                    OsStr::new(target.as_str()),
                ],
                network,
                exit_code,
                true,
            )?;
            let reader = after()?;
            let changed = changes(&reader)?;
            let head_after = resolve(&reader, b"HEAD")?;
            if head_after.as_deref() == Some(target.as_str()) {
                let mut outcome = Outcome::new("succeeded", "", "", changed);
                if !ran.success() {
                    outcome.reason = Some("exit_status".into());
                    outcome.detail = Some(
                        "Fast-forwarded, but Git reported an error afterwards (a post-merge hook?); see its output".into(),
                    );
                }
                return Ok(outcome);
            }
            if head_after.as_deref() != Some(head.as_str()) {
                return Ok(Outcome::new(
                    "failed",
                    "unexpected_head",
                    "HEAD moved, but not to the upstream's commit; check the project's history",
                    changed,
                ));
            }
            if let Some(outcome) = interrupted_update(
                &root,
                &untracked_before,
                &format!("git merge --ff-only {target}"),
                &changed,
                false,
            )? {
                return Ok(outcome);
            }
            if ran.success() {
                return Ok(Outcome::new(
                    "failed",
                    "git_failed",
                    "Git finished without fast-forwarding; see its output",
                    changed,
                ));
            }
            Ok(unsuccessful(&ran, network, changed))
        }
        Kind::Push => {
            let raw = before.status.branch.clone().context("no branch")?;
            let mut local = b"refs/heads/".to_vec();
            local.extend_from_slice(&raw);
            // The confirmed commit (v2), else the branch: never HEAD, so a
            // branch checked out in Terminal meanwhile is never pushed, and
            // with v2 commits made after the confirmation never ride along.
            let source = job
                .expected
                .head
                .as_ref()
                .map(|h| h.as_bytes().to_vec())
                .unwrap_or_else(|| local.clone());
            let mut published = None;
            let ran = match before.branch.as_ref().filter(|b| b.upstream_ref.is_some()) {
                Some(branch) => {
                    let remote = branch.remote.as_deref().context("no remote")?;
                    let mut refspec = source.clone();
                    refspec.push(b':');
                    refspec.extend_from_slice(branch.remote_ref.as_deref().context("no upstream")?);
                    run(
                        vec![
                            OsStr::new("push"),
                            OsStr::new("--no-follow-tags"),
                            OsStr::new("--recurse-submodules=no"),
                            OsStr::from_bytes(remote),
                            OsStr::from_bytes(&refspec),
                        ],
                        network,
                        exit_code,
                        false,
                    )?
                }
                None => {
                    let mut refspec = source.clone();
                    refspec.push(b':');
                    refspec.extend_from_slice(&local);
                    if job.expected.head.is_some() {
                        // `--set-upstream` sets nothing for a commit pushed by
                        // its id: the upstream is set after the push instead.
                        published = Some(raw.clone());
                    }
                    let mut args = vec![
                        OsStr::new("push"),
                        OsStr::new("--no-follow-tags"),
                        OsStr::new("--recurse-submodules=no"),
                    ];
                    if published.is_none() {
                        args.push(OsStr::new("--set-upstream"));
                    }
                    args.extend([OsStr::new("origin"), OsStr::from_bytes(&refspec)]);
                    run(args, network, exit_code, false)?
                }
            };
            if ran.success() {
                if let Some(raw) = &published {
                    // What `--set-upstream` writes: branch.<name>.remote/merge.
                    let mut remote_key = b"branch.".to_vec();
                    remote_key.extend_from_slice(raw);
                    let mut merge_key = remote_key.clone();
                    remote_key.extend_from_slice(b".remote");
                    merge_key.extend_from_slice(b".merge");
                    for (key, value) in
                        [(remote_key, b"origin".to_vec()), (merge_key, local.clone())]
                    {
                        let set = run(
                            vec![
                                OsStr::new("config"),
                                OsStr::from_bytes(&key),
                                OsStr::from_bytes(&value),
                            ],
                            Duration::from_secs(30),
                            exit_code,
                            false,
                        )?;
                        if !set.success() {
                            let changed = changes(&after()?)?;
                            let mut outcome = Outcome::new("succeeded", "", "", changed);
                            outcome.reason = Some("exit_status".into());
                            outcome.detail = Some(
                                "Pushed, but Git couldn't set origin as the branch's upstream; see its output".into(),
                            );
                            return Ok(outcome);
                        }
                    }
                }
            }
            let reader = after()?;
            let changed = changes(&reader)?;
            if !ran.success() {
                return Ok(unsuccessful(&ran, network, changed));
            }
            // Pushed: the remote-tracking branch now holds what was pushed.
            let pushed = match &job.expected.head {
                Some(head) => Some(head.clone()),
                None => resolve(&reader, &local)?,
            };
            if changed["upstream_after"] != json!(pushed) {
                let mut outcome = Outcome::new("succeeded", "", "", changed);
                outcome.reason = Some("tracking_not_updated".into());
                outcome.detail = Some(
                    "Git reported success, but the remote-tracking branch doesn't show the pushed commit; fetch to check".into(),
                );
                return Ok(outcome);
            }
            Ok(Outcome::new("succeeded", "", "", changed))
        }
        Kind::Switch(target) => {
            let limit = deadline(SWITCH_DEADLINE);
            if read_status(reader)?.tracked_changes() {
                return Ok(Outcome::new(
                    "refused",
                    "dirty",
                    "The project got uncommitted changes; commit or discard them before switching branches",
                    Value::Null,
                ));
            }
            let untracked_before = untracked_paths(reader)?;
            let mut target_ref = b"refs/heads/".to_vec();
            target_ref.extend_from_slice(target.as_bytes());
            let target_commit = resolve(reader, &target_ref)?.context("the branch is gone")?;
            if !begin_marked_update(
                job,
                &target_commit,
                head_before.as_deref().unwrap_or_default(),
                &untracked_before,
                limit,
            )? {
                return Ok(Outcome::new(
                    "cancelled",
                    "cancelled",
                    "Stopped on request; nothing was changed",
                    Value::Null,
                ));
            }
            let ran = run(
                vec![
                    OsStr::new("switch"),
                    OsStr::new("--no-guess"),
                    OsStr::new("--no-progress"),
                    OsStr::new("--no-overwrite-ignore"),
                    OsStr::new(target.as_str()),
                ],
                limit,
                exit_code,
                true,
            )?;
            let reader = after()?;
            let changed = json!({
                "head_before": head_before,
                "head_after": resolve(&reader, b"HEAD")?,
                "branch_before": before.status.branch.as_deref().map(display),
                "branch_after": read_status(&reader).ok().and_then(|s| s.branch).as_deref().map(display),
            });
            let mut target_ref = b"refs/heads/".to_vec();
            target_ref.extend_from_slice(target.as_bytes());
            let on_target = reader
                .text(&["symbolic-ref", "-q", "HEAD"])
                .is_ok_and(|head| head.as_bytes() == target_ref)
                && resolve(&reader, &target_ref)? == resolve(&reader, b"HEAD")?;
            if on_target {
                let mut outcome = Outcome::new("succeeded", "", "", changed);
                if !ran.success() {
                    outcome.reason = Some("exit_status".into());
                    outcome.detail = Some(
                        "Switched, but Git reported an error afterwards (a post-checkout hook?); see its output".into(),
                    );
                }
                return Ok(outcome);
            }
            if changed["head_after"] != json!(head_before)
                || changed["branch_after"] != changed["branch_before"]
            {
                return Ok(Outcome::new(
                    "failed",
                    "unexpected_head",
                    "The checkout changed, but not to that branch; check it with git status in Terminal",
                    changed,
                ));
            }
            if let Some(outcome) = interrupted_update(
                &root,
                &untracked_before,
                &format!("git switch {target}"),
                &changed,
                false,
            )? {
                return Ok(outcome);
            }
            if ran.success() {
                return Ok(Outcome::new(
                    "failed",
                    "git_failed",
                    "Git finished without switching; see its output",
                    changed,
                ));
            }
            Ok(unsuccessful(&ran, limit, changed))
        }
    }
}

#[cfg(test)]
mod tests {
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
            ok(json!({"id":"p","operation":"switch","branch":"topic","confirmed":false}))
                .unwrap_err()["reason"],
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
            classify("error: The following untracked working tree files would be overwritten by checkout").0,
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
}
