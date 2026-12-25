//! NL7: what Noon left in a user's repository that no task answers for: a worktree
//! record or an ISO entry of a workspace in this data folder, an `atlas/<task>` branch,
//! the settings of one that is gone, and Noon's own files once no workspace is left.
//! They come from a project folder that was away, a branch that was in use, or a data
//! folder deleted by hand.
//!
//! This only finds them, and drops what is nobody's work. What may be work becomes a
//! removed task again (`server/leftovers.rs`), so it is judged, asked about and deleted
//! as any other. A workspace whose folder is missing, unless this Noon noted that it
//! deleted it, may only be away (another disk, a data folder set aside, another Mac on the
//! same disk): it goes only if the user says so.
//!
//! A branch alone doesn't say whose it is, so only one that this Noon noted as left
//! (`workspace_discard::Left`) counts, while it is where it was and nobody uses it.
//! Another Noon's workspaces, and branches somebody made or took over, are left alone.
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
    collections::{BTreeMap, BTreeSet, HashMap, HashSet},
    fs,
    io::Read,
    os::unix::fs::MetadataExt,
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
    /// Its folder is missing, and not because this Noon deleted it.
    pub away: bool,
}

pub struct Found {
    pub orphans: Vec<Orphan>,
    /// Noted ones of which nothing is left, or whose branch somebody took over.
    pub settled: Vec<String>,
}

/// What the tasks Noon knows say about themselves.
pub struct Known {
    /// Every task's id, whatever its project.
    pub tasks: HashSet<String>,
    /// This project's tasks whose workspaces were freed, and the branch each was merged
    /// into: nothing of them should be here.
    pub freed: Vec<(Session, Option<String>)>,
    /// What this Noon's removals left in this project, and the kept branch's commit.
    pub left: HashMap<String, Option<String>>,
}

fn task(name: &str) -> Option<&str> {
    let id = name.get(..36).filter(|_| name.len() == 36)?;
    let parsed = crate::ids::Uuid::parse_str(id).ok()?;
    (parsed.to_string() == id).then_some(id)
}

/// ISO's state file, if this version knows all of what it says: its version, and the
/// state and shape of every entry. Anything else was written by another version, or is
/// damaged, and is left alone.
pub(crate) fn state(common: &Path) -> Option<serde_json::Value> {
    let path = common.join("atlas-iso/state.json");
    let kind = fs::symlink_metadata(&path).ok()?;
    if !kind.is_file() || kind.nlink() != 1 || kind.len() > STATE_LIMIT {
        return None;
    }
    let mut text = Vec::new();
    let file = fs::File::open(&path).ok()?;
    file.take(STATE_LIMIT).read_to_end(&mut text).ok()?;
    let raw: serde_json::Value = serde_json::from_slice(&text).ok()?;
    let known = |entry: &serde_json::Value| {
        let read: Option<iso_code::state::ActiveWorktreeEntry> =
            serde_json::from_value(entry.clone()).ok();
        // An unknown state is read as another one.
        read.and_then(|read| serde_json::to_value(read.state).ok())
            .is_some_and(|state| state == entry["state"])
    };
    let version = raw["schema_version"] == 2 && raw.get("version").is_none_or(|v| v == 2);
    let entries = raw["active_worktrees"].as_object()?;
    (version && entries.values().all(known)).then_some(raw)
}

/// The ISO entries: each one's task and whether its workspace is in `workspaces`.
fn entries(common: &Path, workspaces: &Path) -> BTreeMap<String, bool> {
    let state = state(common).unwrap_or_default();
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

/// Looks through one project's repository. Reads only, but for the settings of branches
/// that are gone, what a freed task left, and Noon's own files when nothing needs them.
pub fn settle(
    repository: &Repository,
    data: &Path,
    known: &Known,
    deadline: Instant,
) -> Result<Found> {
    repository.validate_until(deadline)?;
    let workspaces = data.join("workspaces");
    let common = repository.common();
    let root = loss::project(repository, deadline)?;

    let mut ours: BTreeSet<String> = BTreeSet::new();
    let mut heads: BTreeMap<String, String> = BTreeMap::new();
    for (record, checkout) in nested::records(common, |_| true)? {
        let head = fs::read_to_string(record.join("HEAD")).unwrap_or_default();
        let head = head.trim();
        let inside = checkout.strip_prefix(&workspaces).ok();
        let first = inside.and_then(|at| at.components().next());
        let first = first.and_then(|name| name.as_os_str().to_str());
        if let Some(id) = first.and_then(task) {
            ours.insert(id.to_owned());
            heads.insert(id.to_owned(), head.to_owned());
        }
    }
    let used: HashSet<String> = discard::used_branches(&root, common)?
        .into_iter()
        .filter(|(at, _)| !at.starts_with(&workspaces))
        .map(|(_, name)| name)
        .collect();
    let registered = entries(common, &workspaces);
    let listing = root.bytes(&[
        "for-each-ref",
        "--format=%(refname:lstrip=2) %(objectname)",
        "refs/heads/atlas/",
    ])?;
    let listing = String::from_utf8_lossy(&listing).into_owned();
    let branches: BTreeMap<&str, &str> = listing
        .lines()
        .filter_map(|line| line.split_once(' '))
        .collect();
    ours.extend(
        registered
            .iter()
            .filter(|(_, ours)| **ours)
            .map(|(id, _)| id.clone()),
    );

    // A branch left behind goes only from where it was left, once nobody uses it.
    let free = |id: &str| {
        let name = format!("atlas/{id}");
        match (branches.get(name.as_str()), known.left.get(id)) {
            (None, _) => true,
            (Some(_), None) => false,
            (Some(at), Some(tip)) => {
                !used.contains(&name) && tip.as_deref().is_none_or(|tip| tip == *at)
            }
        }
    };
    let mut settled = Vec::new();
    for (id, tip) in &known.left {
        let at = branches.get(format!("atlas/{id}").as_str());
        let moved = at.is_some_and(|at| tip.as_deref().is_some_and(|tip| tip != *at));
        if ours.contains(id) {
            continue;
        }
        // While its task is here, the note says what may go with it (`Target::left`).
        if at.is_none() || moved && !known.tasks.contains(id) {
            settled.push(id.clone());
        } else if !known.tasks.contains(id) && !registered.contains_key(id) && free(id) {
            ours.insert(id.clone());
        }
    }
    for (session, into) in &known.freed {
        let id = &session.id;
        let there = ours.contains(id) || branches.contains_key(session.branch.as_str());
        if there && free(id) {
            let left = known.left.get(id).and_then(Option::as_ref);
            again(repository, data, session, into.as_deref(), left, &root);
        }
    }

    let mut orphans = Vec::new();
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
        let folder = fs::symlink_metadata(workspaces.join(&id)).is_ok();
        orphans.push(Orphan {
            away: !folder && !known.left.contains_key(&id),
            title: (!projects && !subject.is_empty()).then_some(subject),
            id,
            commit,
        });
    }

    settings(&root, &branches, known);
    if orphans.is_empty() {
        discard::forget_repository(repository, None)?;
    }
    Ok(Found { orphans, settled })
}

/// Once more what a freed task left: its branch was in use then, or its ISO entry
/// couldn't be read.
fn again(
    repository: &Repository,
    data: &Path,
    session: &Session,
    into: Option<&str>,
    left: Option<&String>,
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
                left: left.cloned(),
            };
            discard::discard(&[target], data).map_err(|failure| failure.error)
        },
    );
    match tried {
        Ok(left) if left.is_empty() => {}
        Ok(left) => diag!("still left of freed task {}: {left:?}", session.id),
        Err(error) => diag!("what is left of freed task {}: {error:#}", session.id),
    }
}

/// `[branch "atlas/<task>"]` sections whose branch is gone. A running task's stay.
fn settings(root: &GitReader, branches: &BTreeMap<&str, &str>, known: &Known) {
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
        if branches.contains_key(branch) || known.tasks.contains(id) && !freed {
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
