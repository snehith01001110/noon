//! PL11: Update from the project's branch. Merging the project's branch into the
//! task's is mechanical when it is clean, so Noon makes that merge commit in the task's
//! workspace itself: only on the task's own branch, at the commits the app was shown,
//! with nothing uncommitted, never when merging conflicts (that is the agent's to
//! resolve), and with the merge check's own safeguards (no custom merge driver runs,
//! no content filter is bypassed). The commit is built from `merge-tree`'s tree
//! (`commit-tree`, with the user's name, no hooks), then the branch moves to it with
//! `merge --ff-only --no-overwrite-ignore`, which leaves any file Git would overwrite
//! alone, ignored ones included. Interrupted
//! before that last step, nothing visible changed (an unreachable commit object);
//! during it, Git's own fast-forward is all or nothing for the branch.

use crate::git_ops::{execute, refused, user_git, Ran, STOP};
use crate::review::GitReader;
use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::{path::Path, sync::atomic::AtomicBool, time::Duration};

const LIMIT: usize = 4 * 1024 * 1024;

/// What `session.git.update` asks: the project's branch and the commits the app
/// showed (the task's head and the branch's), so nothing else is merged.
#[derive(Debug)]
pub struct Update {
    pub target_ref: String,
    pub expected_target: String,
    pub expected_head: String,
}

pub fn update(
    reader: &GitReader,
    root: &Path,
    branch: &str,
    request: &Update,
    cancel: &AtomicBool,
) -> Result<Value> {
    let head_ref = reader
        .text(&["symbolic-ref", "-q", "HEAD"])
        .unwrap_or_default();
    if head_ref != format!("refs/heads/{branch}") {
        return Ok(refused(
            "not_on_task_branch",
            "The workspace isn't on the task's own branch; Noon updates only that branch",
        ));
    }
    let head = reader.text(&["rev-parse", "--verify", "HEAD^{commit}"])?;
    let target = reader
        .text(&[
            "rev-parse",
            "--verify",
            &format!("{}^{{commit}}", request.target_ref),
        ])
        .context("The project's branch is missing")?;
    if head != request.expected_head || target != request.expected_target {
        return Ok(refused(
            "moved",
            "A branch moved since this was shown; check again",
        ));
    }
    let (_, status, truncated) = reader.status_bytes(
        &[
            "status",
            "--porcelain=v1",
            "-z",
            "--untracked-files=normal",
            "--ignore-submodules=none",
        ],
        64 * 1024,
    )?;
    if !status.is_empty() || truncated {
        return Ok(refused(
            "uncommitted",
            "The workspace has uncommitted files; commit them (or ask the agent to) first",
        ));
    }
    let (behind, _, _) =
        reader.status_bytes(&["merge-base", "--is-ancestor", &target, &head], 0)?;
    if !behind {
        return Ok(refused(
            "up_to_date",
            "The task's branch already has these commits",
        ));
    }
    // The merge check's safeguards: Noon never runs a repository's merge driver, and
    // never merges content whose filter it turned off.
    if !reader.config_names(r"^merge\..*\.driver$")?.is_empty() {
        return Ok(refused(
            "merge_driver_configured",
            "A custom merge driver is configured; Noon doesn't run repository merge commands",
        ));
    }
    let (none, base, _) = reader.status_bytes(&["merge-base", &head, &target], 4096)?;
    if none {
        return Ok(refused("no_merge_base", "The branches share no history"));
    }
    let base = String::from_utf8(base)?.trim_end().to_owned();
    for tip in [&head, &target] {
        let paths = crate::integration::changed_paths(reader, &base, tip)?;
        if reader.paths_use_disabled_filter(paths, Some(tip))? {
            return Ok(refused(
                "filtered_content",
                "Changed files use a content filter (such as Git LFS); the result would be unreliable",
            ));
        }
    }
    let (conflicted, raw, truncated) = reader.status_bytes(
        &[
            "-c",
            "merge.renormalize=false",
            "merge-tree",
            "--write-tree",
            "--name-only",
            "-z",
            "--messages",
            &head,
            &target,
        ],
        LIMIT,
    )?;
    let parsed = crate::integration::parse(&raw, truncated)?;
    if conflicted {
        let paths: Vec<String> = parsed
            .entries
            .iter()
            .map(|(path, _)| String::from_utf8_lossy(path).into_owned())
            .collect();
        let mut reply = refused(
            "conflicts",
            "Merging the project's branch into this one conflicts; ask the agent to resolve it",
        );
        reply["paths"] = json!(paths);
        reply["paths_truncated"] = json!(parsed.truncated);
        return Ok(reply);
    }
    let name = request
        .target_ref
        .strip_prefix("refs/heads/")
        .unwrap_or(&request.target_ref);
    let message = format!("Merge branch '{name}' into {branch}");
    let mut command = user_git(root);
    command.args([
        "commit-tree",
        &parsed.tree,
        "-p",
        &head,
        "-p",
        &target,
        "-m",
        &message,
    ]);
    let ran = execute(command, Duration::from_secs(30), cancel, STOP)?;
    let Some(commit) = object_id(&ran) else {
        return Ok(json!({"result":"failed","reason":"commit_failed",
            "detail":"Git didn't make the merge commit; see its output (is your name and email set?)",
            "output":ran.output,"output_truncated":ran.truncated}));
    };
    // Tests (debug builds) hold the update here, after the commit object and before
    // the branch moves, to stop the runtime in the middle.
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_TEST_UPDATE_PAUSE_MS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        std::thread::sleep(Duration::from_millis(ms));
    }
    // The branch moves only if it is still where it was; Git refuses to overwrite a file.
    if reader.text(&["rev-parse", "--verify", "HEAD^{commit}"])? != head {
        return Ok(refused(
            "moved",
            "The task's branch moved while updating; nothing was changed",
        ));
    }
    let mut command = user_git(root);
    command.args([
        "-c",
        "core.hooksPath=/dev/null",
        "merge",
        "--ff-only",
        // An ignored file (a local `.env`, a build) the project's branch now tracks
        // is never replaced: Git refuses instead (it overwrites them by default).
        "--no-overwrite-ignore",
        "--no-edit",
        &commit,
    ]);
    let ran = execute(command, Duration::from_secs(120), cancel, STOP)?;
    let after = reader.text(&["rev-parse", "--verify", "HEAD^{commit}"])?;
    if after != commit {
        return Ok(json!({"result":"failed","reason":"update_failed",
            "detail":if after == head { "Git didn't move the branch; nothing changed. See its output" }
                else { "The branch moved elsewhere during the update; check the workspace's history" },
            "output":ran.output,"output_truncated":ran.truncated}));
    }
    Ok(
        json!({"result":"ok","commit":commit,"merged":target,"summary":message,
        "output":ran.output,"output_truncated":ran.truncated}),
    )
}

/// The object id `commit-tree` printed (its last line).
fn object_id(ran: &Ran) -> Option<String> {
    if !ran.success() {
        return None;
    }
    let line = ran
        .output
        .lines()
        .rev()
        .find(|l| !l.trim().is_empty())?
        .trim();
    (matches!(line.len(), 40 | 64) && line.chars().all(|c| c.is_ascii_hexdigit()))
        .then(|| line.to_owned())
}
