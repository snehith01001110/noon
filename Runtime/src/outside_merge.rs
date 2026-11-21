//! OG1 (OUTSIDE_GIT_SPRINT.md): a task merged into its project's branch by anyone
//! (`git merge --ff-only atlas/<id>` in a terminal, a merge commit, a pull that brings
//! a merged pull request) is merged for Noon, not only a merge Noon made.
//!
//! The runtime (`server::landed`) keeps, per project, the commit each branch had
//! when it last looked (`metadata` `branch_seen:<project>`) and looks again when the
//! checkout's refs change or a minute passed. A look, on a worker with its own
//! deadline, reads the checked-out branch's commit; when it moved forward, it decides
//! which tasks landed in that move and what each changed. The runtime then writes
//! one completed row a task to the merge journal (`integrations`), as Noon's own
//! merge does, so everything that reads the journal follows: the row's "Merged into
//! main", merge news to the other running tasks (PA1, PA2), a task waiting for it
//! (PA5), automatic freeing's days (PL13).
//!
//! Who landed in a move `before` → `after` (both commits of the same branch, `after`
//! containing `before`): the tasks whose branch tip is in `after` and wasn't in
//! `before`, except a task
//! - whose tip is its base (it has no commits of its own);
//! - already recorded at that tip (Noon's merge, or an earlier look);
//! - whose tip is a commit the branch's reflog, in this move, says came from another
//!   task's branch (it took that task's work, as `git merge main` fast-forwarding a
//!   task does);
//! - whose own newest reflog entry is a fast-forward, a reset or its creation, unless
//!   the branch's reflog names it (it took the branch; it landed nothing).
//!
//! A move that doesn't contain the last commit seen (a reset, a rewrite) records
//! nothing. A squash or a rebase done outside Noon isn't recognised (the task's own
//! commit isn't in the branch). No Git runs on the control loop.

use crate::review::GitReader;
use anyhow::{Context, Result};
use std::collections::{BTreeMap, HashSet};
use std::time::{Duration, Instant};

/// A look's deadline: every Git command it runs together.
pub const DEADLINE: Duration = Duration::from_secs(20);
/// At most this many tasks are recorded for one move of a branch.
const MAX_LANDED: usize = 16;
/// The branch's newest reflog entries read for one move.
const REFLOG: usize = 64;

/// A task of the project, as the runtime knows it.
#[derive(Clone, Debug)]
pub struct Task {
    pub id: String,
    /// `atlas/<id>`, without `refs/heads/`.
    pub branch: String,
    pub base_commit: Option<String>,
    /// Running for merge news (PA1's rule): told what a landing changed.
    pub live: bool,
}

pub struct Look {
    pub project: String,
    pub repository: crate::repository_identity::Repository,
    /// The commit each branch had at the last look (`refs/heads/…` → commit).
    pub seen: BTreeMap<String, String>,
    pub tasks: Vec<Task>,
    /// (task, source commit) of every completed row the journal holds for the
    /// project: a landing already recorded isn't recorded again.
    pub recorded: HashSet<(String, String)>,
}

#[derive(Debug, Default)]
pub struct Found {
    pub project: String,
    /// The checked-out branch and its commit now; `None` when detached or unborn
    /// (what was seen stays).
    pub now: Option<(String, String)>,
    pub landed: Vec<Landing>,
    pub error: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Landing {
    pub session: String,
    /// `refs/heads/main`.
    pub target_ref: String,
    /// The task's commit that landed.
    pub tip: String,
    pub before: String,
    pub after: String,
    /// What the task's own commits changed (`merge_news`'s form): from where it
    /// left the branch's last seen commit to its tip.
    pub paths: Vec<(String, String)>,
    /// The project's other running tasks whose branch doesn't have `after`.
    pub live: Vec<String>,
}

pub fn look(look: Look) -> Found {
    let project = look.project.clone();
    match run(&look) {
        Ok((now, landed)) => Found {
            project,
            now,
            landed,
            error: None,
        },
        Err(error) => Found {
            project,
            error: Some(format!("{error:#}")),
            ..Default::default()
        },
    }
}

type Seen = (Option<(String, String)>, Vec<Landing>);

fn run(look: &Look) -> Result<Seen> {
    let deadline = Instant::now() + DEADLINE;
    look.repository.validate_until(deadline)?;
    let git = GitReader::until(look.repository.root(), deadline)?;
    let Some(reference) = crate::integration::symbolic_head(&git)? else {
        return Ok((None, Vec::new()));
    };
    let reference = String::from_utf8(reference).context("the checked-out branch's name")?;
    let Some(after) = crate::integration::commit(&git, &reference)? else {
        return Ok((None, Vec::new()));
    };
    let landed = match look.seen.get(&reference) {
        Some(before) if *before != after => landed(&git, look, &reference, before, &after)?,
        _ => Vec::new(),
    };
    Ok((Some((reference, after)), landed))
}

/// Whether `ancestor` is in `descendant`.
fn contains(git: &GitReader, descendant: &str, ancestor: &str) -> Result<bool> {
    let (not, _, _) =
        git.status_bytes(&["merge-base", "--is-ancestor", ancestor, descendant], 0)?;
    Ok(!not)
}

/// `refs/heads/…` → commit, from `for-each-ref` with `filters` before the pattern.
fn branches(git: &GitReader, filters: &[&str]) -> Result<BTreeMap<String, String>> {
    let mut args = vec!["for-each-ref", "--format=%(refname)%00%(objectname)"];
    args.extend_from_slice(filters);
    args.push("refs/heads/");
    let raw = git.bytes(&args)?;
    Ok(raw
        .split(|b| *b == b'\n')
        .filter_map(|line| {
            let mut fields = line.split(|b| *b == 0);
            let name = String::from_utf8(fields.next()?.to_vec()).ok()?;
            let oid = String::from_utf8(fields.next()?.to_vec()).ok()?;
            Some((name, oid))
        })
        .collect())
}

/// A ref's newest reflog entries (commit, subject), newest first; none when it has
/// no reflog.
fn reflog(git: &GitReader, reference: &str, count: usize) -> Vec<(String, String)> {
    let count = count.to_string();
    let Ok((_, raw, _)) = git.status_bytes(
        &[
            "reflog",
            "show",
            "--format=%H%x00%gs",
            "-n",
            &count,
            reference,
            "--",
        ],
        256 * 1024,
    ) else {
        return Vec::new();
    };
    raw.split(|b| *b == b'\n')
        .filter_map(|line| {
            let (oid, subject) = line.split_at(line.iter().position(|b| *b == 0)?);
            Some((
                String::from_utf8_lossy(oid).into_owned(),
                String::from_utf8_lossy(&subject[1..]).into_owned(),
            ))
        })
        .collect()
}

fn landed(
    git: &GitReader,
    look: &Look,
    reference: &str,
    before: &str,
    after: &str,
) -> Result<Vec<Landing>> {
    if !contains(git, after, before)? {
        // A reset or a rewrite: nothing landed by moving forward.
        return Ok(Vec::new());
    }
    let tasks: BTreeMap<String, &Task> = look
        .tasks
        .iter()
        .map(|t| (format!("refs/heads/{}", t.branch), t))
        .collect();
    let moved = branches(git, &["--merged", after, "--no-merged", before])?;
    if !moved.keys().any(|r| tasks.contains_key(r)) {
        return Ok(Vec::new());
    }
    // This move's entries of the branch's reflog: newest first, down to `before`.
    let window: Vec<(String, String)> = reflog(git, reference, REFLOG)
        .into_iter()
        .take_while(|(oid, _)| oid != before)
        .collect();
    let names = |subject: &str| -> Option<String> {
        tasks
            .iter()
            .find(|(_, t)| subject.contains(t.branch.as_str()))
            .map(|(_, t)| t.id.clone())
    };
    let mut landings = Vec::new();
    for (name, tip) in &moved {
        let Some(task) = tasks.get(name) else {
            continue;
        };
        if task.base_commit.as_deref() == Some(tip.as_str())
            || look.recorded.contains(&(task.id.clone(), tip.clone()))
        {
            continue;
        }
        let named = window
            .iter()
            .any(|(_, s)| names(s).as_deref() == Some(task.id.as_str()));
        let took_another = window
            .iter()
            .any(|(oid, s)| oid == tip && names(s).is_some_and(|id| id != task.id));
        if took_another || (!named && took_the_branch(git, name)) {
            continue;
        }
        landings.push((task.id.clone(), tip.clone()));
        if landings.len() == MAX_LANDED {
            break;
        }
    }
    if landings.is_empty() {
        return Ok(Vec::new());
    }
    // The other running tasks that don't have `after` yet.
    let tips = branches(git, &[])?;
    let mut behind = Vec::new();
    for task in look.tasks.iter().filter(|t| t.live) {
        let Some(tip) = tips.get(&format!("refs/heads/{}", task.branch)) else {
            continue;
        };
        if !contains(git, tip, after)? {
            behind.push(task.id.clone());
        }
    }
    let mut out = Vec::new();
    for (session, tip) in landings {
        let from = git.text(&["merge-base", before, &tip])?;
        let raw = git.bytes(&[
            "diff-tree",
            "-r",
            "--no-renames",
            "--name-status",
            "-z",
            from.trim(),
            &tip,
        ])?;
        out.push(Landing {
            live: behind
                .iter()
                .filter(|id| **id != session)
                .cloned()
                .collect(),
            session,
            target_ref: reference.to_owned(),
            tip,
            before: before.to_owned(),
            after: after.to_owned(),
            paths: crate::merge_news::parse(&raw),
        });
    }
    Ok(out)
}

/// Whether a task branch's newest reflog entry says it took another branch's
/// commits rather than making its own: a fast-forward (`git merge main`, a pull), a
/// reset to another commit, or its creation.
fn took_the_branch(git: &GitReader, branch: &str) -> bool {
    reflog(git, branch, 1).first().is_some_and(|(_, subject)| {
        subject.contains("Fast-forward")
            || subject.starts_with("reset: moving to")
            || subject.starts_with("branch: Created from")
    })
}

#[cfg(test)]
mod tests;
