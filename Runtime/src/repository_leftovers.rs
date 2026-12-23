//! NL7: what Noon left in a user's repository that no task answers for: a worktree
//! record or an ISO entry of a workspace in this data folder, an `atlas/<task>` branch,
//! the settings of one that is gone, and Noon's own files once no workspace is left.
//! They come from an interrupted removal, a project folder that was away, a branch that
//! couldn't go, or a data folder deleted by hand.
//!
//! This only finds them, and drops what is nobody's work. What may be work becomes a
//! removed task again (`server/leftovers.rs`), so it is judged, asked about and deleted
//! as any other.
//!
//! What it leaves alone: a workspace, record or branch of another Noon (its own data
//! folder), and a branch somebody else made or uses, whatever its name.
use crate::{
    database::Session,
    repository_identity::Repository,
    review::GitReader,
    workspace_cleanup_preview as cleanup, workspace_discard as discard,
    workspace_loss::{self as loss, Made},
    workspace_nested as nested,
};
use anyhow::{Context, Result};
use std::{
    collections::{BTreeMap, BTreeSet, HashSet},
    fs,
    io::Read,
    path::Path,
    time::Instant,
};

const STATE_LIMIT: u64 = 16 * 1024 * 1024;

/// Something left of a task that has no record.
#[derive(Debug)]
pub struct Orphan {
    pub id: String,
    /// The first line of its last commit.
    pub title: Option<String>,
    /// A commit it stood at, or the project's.
    pub commit: String,
}

/// What the tasks Noon knows say about themselves.
pub struct Known {
    /// Every task's id, whatever its project.
    pub tasks: HashSet<String>,
    /// This project's tasks whose workspaces were freed, and the branch each was merged
    /// into: nothing of them should be here.
    pub freed: Vec<(Session, Option<String>)>,
}

fn task(name: &str) -> Option<&str> {
    let id = name.get(..36).filter(|_| name.len() == 36)?;
    let parsed = uuid::Uuid::parse_str(id).ok()?;
    (parsed.to_string() == id).then_some(id)
}

/// The ISO entries: each one's task and whether its workspace is in `workspaces`.
fn entries(common: &Path, workspaces: &Path) -> BTreeMap<String, bool> {
    let read = || -> Option<serde_json::Value> {
        let path = common.join("atlas-iso/state.json");
        let kind = fs::symlink_metadata(&path).ok()?;
        if !kind.is_file() || kind.len() > STATE_LIMIT {
            return None;
        }
        let mut text = Vec::new();
        let file = fs::File::open(&path).ok()?;
        file.take(STATE_LIMIT).read_to_end(&mut text).ok()?;
        serde_json::from_slice(&text).ok()
    };
    let state = read().unwrap_or_default();
    let mut found = BTreeMap::new();
    for entry in state["active_worktrees"].as_object().into_iter().flatten() {
        let Some(path) = entry.1["path"].as_str().map(Path::new) else {
            continue;
        };
        let name = path.file_name().and_then(|name| name.to_str());
        if let Some(id) = name.and_then(task) {
            let ours = path.parent() == Some(workspaces);
            *found.entry(id.to_owned()).or_insert(true) &= ours;
        }
    }
    found
}

/// Whether Noon made this branch: it began at a commit. One that began at a remote
/// branch is somebody's checkout of another Mac's task.
fn made_by_noon(root: &GitReader, branch: &str) -> bool {
    let name = format!("refs/heads/{branch}");
    let Ok((false, log, false)) = root.status_bytes(
        &["reflog", "show", "--format=%gs", &name, "--"],
        4 * 1024 * 1024,
    ) else {
        return false;
    };
    let log = String::from_utf8_lossy(&log);
    let first = log.lines().next_back().unwrap_or_default();
    first
        .strip_prefix("branch: Created from ")
        .is_some_and(|from| {
            from == "HEAD" || from.len() >= 40 && from.bytes().all(|b| b.is_ascii_hexdigit())
        })
}

/// Looks through one project's repository. Reads only, but for the settings of branches
/// that are gone, what a freed task left, and Noon's own files when nothing needs them.
pub fn settle(
    repository: &Repository,
    data: &Path,
    known: &Known,
    deadline: Instant,
) -> Result<Vec<Orphan>> {
    repository.validate_until(deadline)?;
    let workspaces = data.join("workspaces");
    let common = repository.common();
    let root = loss::project(repository, deadline)?;

    let mut ours: BTreeSet<String> = BTreeSet::new();
    let mut elsewhere: HashSet<String> = HashSet::new();
    let mut heads: BTreeMap<String, String> = BTreeMap::new();
    for (record, checkout) in nested::records(common, |_| true)? {
        let head = fs::read_to_string(record.join("HEAD")).unwrap_or_default();
        let head = head.trim();
        let inside = checkout.strip_prefix(&workspaces).ok();
        let first = inside.and_then(|at| at.components().next());
        match first
            .and_then(|name| name.as_os_str().to_str())
            .and_then(task)
        {
            Some(id) => {
                ours.insert(id.to_owned());
                heads.insert(id.to_owned(), head.to_owned());
            }
            None => {
                elsewhere.extend(head.strip_prefix("ref: refs/heads/").map(str::to_owned));
            }
        }
    }
    let own = fs::read_to_string(common.join("HEAD")).unwrap_or_default();
    elsewhere.extend(
        own.trim()
            .strip_prefix("ref: refs/heads/")
            .map(str::to_owned),
    );
    let registered = entries(common, &workspaces);
    let listing = root.bytes(&[
        "for-each-ref",
        "--format=%(refname:short)",
        "refs/heads/atlas/",
    ])?;
    let listing = String::from_utf8_lossy(&listing).into_owned();
    let branches: BTreeSet<&str> = listing.lines().collect();
    ours.extend(
        registered
            .iter()
            .filter(|(_, ours)| **ours)
            .map(|(id, _)| id.clone()),
    );

    for (session, into) in &known.freed {
        let id = &session.id;
        if ours.contains(id) || branches.contains(session.branch.as_str()) {
            again(repository, data, session, into.as_deref(), &root);
        }
    }

    let mut orphans = Vec::new();
    for branch in &branches {
        let Some(id) = branch.strip_prefix("atlas/").and_then(task) else {
            continue;
        };
        if !known.tasks.contains(id)
            && !ours.contains(id)
            && !elsewhere.contains(*branch)
            && !registered.contains_key(id)
            && made_by_noon(&root, branch)
        {
            ours.insert(id.to_owned());
        }
    }
    for id in ours.into_iter().filter(|id| !known.tasks.contains(id)) {
        let branch = format!("refs/heads/atlas/{id}");
        let at = heads.get(&id).filter(|head| !head.starts_with("ref:"));
        let names = [Some(branch.as_str()), at.map(String::as_str), Some("HEAD")];
        let read = |name: &str| {
            let format = [
                "log",
                "-1",
                "--no-show-signature",
                "--format=%H%n%s",
                name,
                "--",
            ];
            let (missing, text, _) = root.status_bytes(&format, 64 * 1024).ok()?;
            let text = String::from_utf8_lossy(&text).into_owned();
            let (commit, subject) = text.split_once('\n')?;
            (!missing).then(|| (commit.to_owned(), subject.trim().to_owned()))
        };
        let found = names
            .into_iter()
            .flatten()
            .find_map(|name| Some((name == "HEAD", read(name)?)));
        let (projects, (commit, subject)) = found.context("The project has no commit")?;
        orphans.push(Orphan {
            title: (!projects && !subject.is_empty()).then_some(subject),
            id,
            commit,
        });
    }

    settings(&root, &branches, known);
    if orphans.is_empty() {
        discard::forget_repository(repository, None)?;
    }
    Ok(orphans)
}

/// Once more what a freed task left: its branch was in use then, or its ISO entry
/// couldn't be read.
fn again(
    repository: &Repository,
    data: &Path,
    session: &Session,
    into: Option<&str>,
    root: &GitReader,
) {
    if fs::symlink_metadata(&session.workspace).is_ok() {
        return;
    }
    let tried = cleanup::target(root, into, &format!("refs/heads/{}", session.branch)).and_then(
        |(into, _)| {
            let target = discard::Target {
                session: session.clone(),
                repository: Some(repository.clone()),
                consent: discard::Consent::Merged { into, head: None },
                unused: true,
                wanted: None,
                made: Made::Whole,
            };
            discard::discard(&[target], data).map_err(|failure| failure.error)
        },
    );
    match tried {
        Ok(notes) if notes.is_empty() => {}
        Ok(notes) => diag!(
            "what is left of freed task {}: {}",
            session.id,
            notes.join(" ")
        ),
        Err(error) => diag!("what is left of freed task {}: {error:#}", session.id),
    }
}

/// `[branch "atlas/<task>"]` sections whose branch is gone. A running task's stay.
fn settings(root: &GitReader, branches: &BTreeSet<&str>, known: &Known) {
    let pattern = r"^branch\.atlas/";
    let list = [
        "config",
        "--local",
        "--null",
        "--name-only",
        "--get-regexp",
        pattern,
    ];
    let Ok((false, keys, false)) = root.status_bytes(&list, 4 * 1024 * 1024) else {
        return;
    };
    let keys = String::from_utf8_lossy(&keys).into_owned();
    let sections: BTreeSet<&str> = keys
        .split('\0')
        .filter_map(|key| key.strip_prefix("branch.")?.rsplit_once('.'))
        .map(|(branch, _)| branch)
        .collect();
    for branch in sections {
        let Some(id) = branch.strip_prefix("atlas/").and_then(task) else {
            continue;
        };
        let freed = known.freed.iter().any(|(session, _)| session.id == id);
        if branches.contains(branch) || known.tasks.contains(id) && !freed {
            continue;
        }
        // Made meanwhile, it is somebody's.
        let name = format!("refs/heads/{branch}");
        let there = root.status_bytes(&["show-ref", "--verify", "--quiet", &name], 4096);
        if matches!(there, Ok((true, ..))) {
            discard::forget_branch_settings(root, branch);
        }
    }
}
