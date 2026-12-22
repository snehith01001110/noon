//! A task merged on GitHub (`gh pr merge` in its own terminal, or the website's
//! button) is in the remote's `main`, which nothing on this computer says until
//! someone fetches. While a project has a task whose pushed work isn't in its
//! branch's upstream yet, the runtime (`server::upstream`) fetches that one upstream
//! branch, so `session.changes`' `target_upstream` (OG8) can say "In origin/main".
//!
//! Only the remote-tracking ref moves: no branch, no file, no tag, no `FETCH_HEAD`
//! and no other ref (`--no-tags --no-write-fetch-head`, one branch named, nothing
//! pruned), as the user's Git with the Repository pane's sign-in rules (never a
//! prompt). `git config noon.autoFetch false` turns it off, for a repository or, with
//! `--global`, for all. Runs on a worker, never on the control loop.

use crate::git_ops;
use crate::review::{self, GitReader};
use anyhow::{bail, Result};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// The local reads' deadline, and the fetch's.
const READ: Duration = Duration::from_secs(20);
const NETWORK: Duration = Duration::from_secs(60);

pub struct Job {
    pub root: PathBuf,
    pub common: PathBuf,
    /// The branches of the project's tasks (`atlas/<id>`).
    pub branches: Vec<String>,
    /// Set when the user's own operation starts in the project, and at shutdown.
    pub cancel: Arc<AtomicBool>,
}

#[derive(Debug, PartialEq)]
pub enum Outcome {
    /// No task waits for its remote, or the user turned this off: nothing was run
    /// that uses the network.
    Nothing,
    Fetched,
    Cancelled,
}

/// The branch to fetch: its remote and its name there (`refs/heads/main`).
#[derive(Debug, PartialEq)]
struct Upstream {
    remote: String,
    branch: String,
}

pub fn run(job: &Job) -> Result<Outcome> {
    let reader = GitReader::until(&job.root, Instant::now() + READ)?;
    review::verify_identity(&reader, &job.common)?;
    let Some(upstream) = awaited(&reader, &job.branches)? else {
        return Ok(Outcome::Nothing);
    };
    if job.cancel.load(Ordering::SeqCst) {
        return Ok(Outcome::Cancelled);
    }
    let batch_ssh = git_ops::user_variable("GIT_SSH_COMMAND").is_none()
        && git_ops::user_variable("GIT_SSH").is_none()
        && config(&reader, &["core.sshCommand"])?.is_none();
    let mut command = crate::git_panel::network_git(&reader.root, batch_ssh);
    command.args([
        "fetch",
        "--quiet",
        "--no-tags",
        "--no-prune",
        "--no-recurse-submodules",
        "--no-write-fetch-head",
        "--no-auto-maintenance",
        "--",
        &upstream.remote,
        &upstream.branch,
    ]);
    let ran = git_ops::execute(command, NETWORK, &job.cancel, git_ops::STOP)?;
    if ran.success() {
        return Ok(Outcome::Fetched);
    }
    if job.cancel.load(Ordering::SeqCst) {
        return Ok(Outcome::Cancelled);
    }
    // Git's own words can hold the remote's address: only why, for the log.
    let (reason, _) = crate::git_panel::classify(&ran.output);
    bail!("{}", if ran.timed_out { "timeout" } else { reason });
}

fn config(reader: &GitReader, key: &[&str]) -> Result<Option<String>> {
    let (unset, value, _) = reader.status_bytes(&[&["config", "--get"], key].concat(), 4096)?;
    let value = String::from_utf8_lossy(&value).trim().to_owned();
    Ok((!unset && !value.is_empty()).then_some(value))
}

/// The upstream of the project's checked-out branch, when a task waits for it: one
/// with commits in neither the branch nor its upstream, some of them in another
/// branch of that remote (pushed, by Noon or by the agent, under any name).
fn awaited(reader: &GitReader, tasks: &[String]) -> Result<Option<Upstream>> {
    let (detached, head, _) = reader.status_bytes(&["symbolic-ref", "--quiet", "HEAD"], 4096)?;
    let Ok(head) = String::from_utf8(head) else {
        return Ok(None);
    };
    let head = head.trim_end_matches('\n');
    if detached || !head.starts_with("refs/heads/") {
        return Ok(None);
    }
    let (_, listing, _) = reader.status_bytes(
        &[
            "for-each-ref",
            "--count=1",
            "--format=%(refname)%00%(upstream)%00%(upstream:remotename)%00%(upstream:remoteref)",
            "--",
            head,
        ],
        4096,
    )?;
    let Ok(listing) = String::from_utf8(listing) else {
        return Ok(None);
    };
    let fields: Vec<&str> = listing.trim_end_matches('\n').split('\0').collect();
    let [name, tracking, remote, branch] = fields[..] else {
        return Ok(None);
    };
    if name != head
        || !tracking.starts_with("refs/remotes/")
        || !branch.starts_with("refs/heads/")
        || remote.is_empty()
        || remote == "."
        || crate::integration::commit(reader, tracking)?.is_none()
        || matches!(
            config(reader, &["--type=bool", "noon.autoFetch"]),
            Ok(Some(value)) if value == "false"
        )
    {
        return Ok(None);
    }
    let count = |args: &[&str]| -> Result<u64> {
        Ok(reader
            .text(&[&["rev-list", "--count"], args].concat())?
            .trim()
            .parse()?)
    };
    let (not_head, not_tracking) = (format!("^{head}"), format!("^{tracking}"));
    let remotes = format!("--remotes={remote}");
    for task in tasks {
        let tip = format!("refs/heads/{task}");
        if crate::integration::commit(reader, &tip)?.is_none() {
            continue;
        }
        let own = count(&[&tip, &not_head, &not_tracking])?;
        if own > 0 && count(&[&tip, &not_head, "--not", &remotes])? < own {
            return Ok(Some(Upstream {
                remote: remote.to_owned(),
                branch: branch.to_owned(),
            }));
        }
    }
    Ok(None)
}
