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
//! - that made none of what arrived, unless the branch's reflog names it: no entry of
//!   its own branch's reflog that made a commit (a commit, an amend, a cherry-pick, a
//!   revert, a merge commit, a rebase that ended elsewhere than where it went onto)
//!   names a commit in its tip that `before` lacks. A task that only caught up with the branch (a fast-forward, `rebase
//!   main`, `checkout -B … main`, a reset) took the branch; it landed nothing.
//!
//! A move that doesn't contain the last commit seen (a reset, a rewrite), or whose
//! last commit seen no longer exists, records nothing. A squash or a rebase done outside Noon isn't recognised (the task's own
//! commit isn't in the branch). No Git runs on the control loop.
//!
//! MG7: a move that brings commits no landing does (the user's own, a pull, another
//! branch's, a squash) is news of its own to the running tasks (`branch_moves`).

use crate::branch_moves::{Moved, Moves, Told};
use crate::review::GitReader;
use anyhow::{Context, Result};
use std::collections::{BTreeMap, BTreeSet, HashSet};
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
    /// MG7: the moves already recorded.
    pub told: Vec<Told>,
}

#[derive(Debug, Default)]
pub struct Found {
    pub project: String,
    /// The checked-out branch and its commit now; `None` when detached or unborn
    /// (what was seen stays).
    pub now: Option<(String, String)>,
    pub landed: Vec<Landing>,
    /// MG7: the commits that arrived otherwise, and what a reset took off the branch.
    pub moves: Moves,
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
        Ok((now, news)) => Found {
            project,
            now,
            landed: news.landed,
            moves: news.moves,
            error: None,
        },
        Err(error) => Found {
            project,
            error: Some(format!("{error:#}")),
            ..Default::default()
        },
    }
}

#[derive(Default)]
struct News {
    landed: Vec<Landing>,
    moves: Moves,
}
type Seen = (Option<(String, String)>, News);

fn run(look: &Look) -> Result<Seen> {
    let deadline = Instant::now() + DEADLINE;
    look.repository.validate_until(deadline)?;
    let git = GitReader::until(look.repository.root(), deadline)?;
    let Some(reference) = crate::integration::symbolic_head(&git)? else {
        return Ok((None, News::default()));
    };
    let reference = String::from_utf8(reference).context("the checked-out branch's name")?;
    let Some(after) = crate::integration::commit(&git, &reference)? else {
        return Ok((None, News::default()));
    };
    let mut landed = match look.seen.get(&reference) {
        Some(before) if *before != after => landed(&git, look, &reference, before, &after)?,
        _ => News::default(),
    };
    // (Rows of the checked-out branch need no look at the others.)
    if look.told.iter().any(|r| r.names_another(&reference)) {
        match crate::branch_moves::left(&git, &look.told, || branches(&git, &[]), &after) {
            Ok(left) => landed.moves.here.extend(left),
            Err(error) => diag!("which branches are gone can't be told: {error:#}"),
        }
    }
    Ok((Some((reference, after)), landed))
}

/// Whether `ancestor` is in `descendant`.
pub(crate) fn contains(git: &GitReader, descendant: &str, ancestor: &str) -> Result<bool> {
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
) -> Result<News> {
    // A commit seen once and gone since (a re-clone, gc after a rewrite): as a reset.
    let (missing, _, _) = git.status_bytes(
        &[
            "rev-parse",
            "--verify",
            "--quiet",
            &format!("{before}^{{commit}}"),
        ],
        4096,
    )?;
    if missing {
        return Ok(News::default());
    }
    let mut moved = Moved {
        reference,
        before,
        after,
        forward: contains(git, after, before)?,
        known: BTreeSet::new(),
        behind: &[],
        told: &look.told,
    };
    if !moved.forward {
        // A reset or a rewrite: nothing landed by moving forward.
        return Ok(News {
            moves: moves(git, &moved),
            ..Default::default()
        });
    }
    let landings = who(git, look, reference, before, after)?;
    // The other running tasks that don't have `after` yet.
    let tips = branches(git, &[])?;
    let mut behind = Vec::new();
    for task in look.tasks.iter().filter(|t| t.live) {
        let Some(tip) = tips.get(&format!("refs/heads/{}", task.branch)) else {
            continue;
        };
        if !contains(git, tip, after)? {
            behind.push((task.id.clone(), tip.clone()));
        }
    }
    let mut out = Vec::new();
    for (session, tip) in &landings {
        let from = git.text(&["merge-base", before, tip])?;
        let args = [
            "diff-tree",
            "-r",
            "--no-renames",
            "--name-status",
            "-z",
            from.trim(),
            tip,
        ];
        let (raw, _) = crate::branch_moves::files(git, &args, None)?;
        out.push(Landing {
            live: behind
                .iter()
                .filter(|(id, _)| id != session)
                .map(|(id, _)| id.clone())
                .collect(),
            session: session.clone(),
            target_ref: reference.to_owned(),
            tip: tip.clone(),
            before: before.to_owned(),
            after: after.to_owned(),
            paths: crate::merge_news::parse(&raw),
        });
    }
    let tips = landings.iter().chain(&look.recorded);
    moved.known = tips.map(|(_, tip)| tip.as_str()).collect();
    moved.behind = &behind;
    Ok(News {
        landed: out,
        moves: moves(git, &moved),
    })
}

/// The move's own news. A failure (Git past its time limit in a huge repository) costs
/// only that: the landings stand, and the look isn't repeated for ever.
fn moves(git: &GitReader, moved: &Moved) -> Moves {
    crate::branch_moves::since(git, moved).unwrap_or_else(|error| {
        diag!("what {} gained can't be told: {error:#}", moved.reference);
        Moves::default()
    })
}

/// The tasks that landed in the move, each with its tip.
fn who(
    git: &GitReader,
    look: &Look,
    reference: &str,
    before: &str,
    after: &str,
) -> Result<Vec<(String, String)>> {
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
        if took_another || (!named && !made_some(git, name, tip, before)?) {
            continue;
        }
        landings.push((task.id.clone(), tip.clone()));
        if landings.len() == MAX_LANDED {
            break;
        }
    }
    Ok(landings)
}

/// How many of a task branch's newest reflog entries are read for its own commits.
const OWN_REFLOG: usize = 64;

/// Whether the task made any of what arrived: an entry of its branch's reflog that
/// made a commit names one in `tip` that `before` lacks. A branch with no reflog
/// (`core.logAllRefUpdates` off) counts as having made it (ancestry alone decides).
pub(crate) fn made_some(git: &GitReader, branch: &str, tip: &str, before: &str) -> Result<bool> {
    let entries = reflog(git, branch, OWN_REFLOG);
    if entries.is_empty() {
        return Ok(true);
    }
    for (oid, subject) in entries {
        let made = ["commit", "cherry-pick", "revert", "am:"]
            .iter()
            .any(|p| subject.starts_with(p))
            || (subject.starts_with("merge ") && subject.contains("Merge made by"))
            // A rebase's picks are on the detached HEAD; the branch gets "…(finish):
            // refs/heads/x onto <commit>", which made commits when it ended elsewhere.
            || (subject.contains("(finish):")
                && subject
                    .rsplit_once(" onto ")
                    .is_some_and(|(_, onto)| onto.trim() != oid));
        // An entry naming an object gone since (reflog expiry, gc) is skipped.
        if made
            && contains(git, tip, &oid).unwrap_or(false)
            && !contains(git, before, &oid).unwrap_or(true)
        {
            return Ok(true);
        }
    }
    Ok(false)
}

#[cfg(test)]
mod moves_tests;
#[cfg(test)]
mod tests;
