//! WL4: a removed task leaves nothing behind. The user confirmed deleting the
//! task with whatever work it holds, after being told what that is (`look`), so
//! nothing here asks for a proof of merged work, as Workspace Cleanup does.
//! What goes: the workspace folder, its Git registration, its ISO entry, its
//! branch with the branch's settings, and (the caller's part) the task's record.
//!
//! NL1: a finished task's merged workspace is freed the same way, its record
//! kept: nothing was confirmed, so it goes only while it holds nothing
//! (`Consent::Merged`), which is judged once, under the project's lock. What the
//! repository does meanwhile (a commit, a fetch, a `git status`) stops nothing.
//!
//! What it never does: act on a folder that isn't `<data>/workspaces/<task>`,
//! follow a link, cross a mount, delete another repository's worktree kept in
//! an ignored folder, or delete work the user wasn't told about: the state they
//! saw is compared under the project's operation lock first.
//!
//! The folder is renamed into `<data>/removing` first, which is what decides:
//! before it nothing has changed; after it every step can be repeated, and a
//! large folder is deleted there without holding the project's lock. A file saved
//! while it was being judged is caught there too: it is judged once more under a
//! name no program knows, and put back if anything differs.
use crate::{
    database::Session,
    repository_identity::Repository,
    review::{verify_identity, GitReader},
    workspace_cleanup_files as files,
};
use anyhow::{bail, Context, Result};
use iso_code::{
    lock::StateLock,
    restricted::{DirectoryIdentity, OwnerIntent},
    WorktreeError,
};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    fs,
    os::unix::ffi::OsStrExt,
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};

/// The metadata key of a confirmed removal that hasn't finished.
pub const INTENT: &str = "workspace_discard:";
const STATUS_LIMIT: usize = 16 * 1024 * 1024;
const INDEX_LIMIT: usize = 64 * 1024 * 1024;

/// What deleting one workspace would lose. A count is None when it can't be
/// read (a broken checkout, a repository that is gone).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Loss {
    pub folder: bool,
    /// Commits on no other branch, remote branch or tag.
    pub commits: Option<u64>,
    pub changed: Option<u64>,
    pub untracked: Option<u64>,
    /// The branch's commit, when it has one.
    tip: Option<String>,
    /// The checkout's own commit.
    pub head: Option<String>,
    /// The user locked the worktree themselves (`git worktree lock`).
    pub locked: bool,
    /// The branch couldn't be read: whether it is there isn't known.
    unread: bool,
    /// `<branch commit>:<commits>:<digest of HEAD and which files>`, "?" for
    /// what couldn't be read; compared before deleting (`confirmed`).
    pub state: String,
}
impl Loss {
    pub fn nothing(&self) -> bool {
        self.commits == Some(0) && self.changed == Some(0) && self.untracked == Some(0)
    }
    pub fn json(&self, session: &Session) -> Value {
        json!({"session_id": session.id, "project_id": session.project_id, "folder": self.folder,
            "commits": self.commits, "changed_files": self.changed,
            "untracked_files": self.untracked, "state": self.state})
    }
}

/// The task's own folder, or a refusal: only `<data>/workspaces/<task>`.
fn own_path(session: &Session, data: &Path) -> Result<PathBuf> {
    uuid::Uuid::parse_str(&session.id).context("Not a task's workspace")?;
    let path = data.join("workspaces").join(&session.id);
    if Path::new(&session.workspace) != path || session.branch != format!("atlas/{}", session.id) {
        bail!("This task's folder isn't one Noon made; nothing was deleted");
    }
    Ok(path)
}
fn folder_exists(path: &Path) -> Result<bool> {
    match fs::symlink_metadata(path) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error.into()),
        Ok(meta) if meta.is_dir() => Ok(true),
        Ok(_) => bail!(
            "{} isn't the folder Noon made; nothing was deleted",
            path.display()
        ),
    }
}
fn trash(data: &Path) -> PathBuf {
    data.join("removing")
}
/// The repository, unless it is gone or another one is in its place.
fn present(repository: Option<&Repository>) -> Option<&Repository> {
    repository.filter(|r| r.validate_directories().is_ok())
}
fn commit(reader: &GitReader, name: &str) -> Result<Option<String>> {
    let name = format!("{name}^{{commit}}");
    let (missing, bytes, _) =
        reader.status_bytes(&["rev-parse", "--verify", "--quiet", &name], 4096)?;
    let oid = String::from_utf8(bytes)?.trim().to_owned();
    Ok((!missing && !oid.is_empty()).then_some(oid))
}

/// The folders in the repository's `.git/worktrees` that name this workspace
/// (Git writes the path relative to the folder with `worktree.useRelativePaths`).
fn registrations(repository: &Repository, workspace: &Path) -> Result<Vec<PathBuf>> {
    let worktrees = repository.common().join("worktrees");
    let listed = match fs::read_dir(&worktrees) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        other => other?,
    };
    let pointer = workspace.join(".git");
    let mut found = Vec::new();
    for item in listed {
        let folder = item?.path();
        let Ok(named) = fs::read(folder.join("gitdir")) else {
            continue;
        };
        let named = named.strip_suffix(b"\n").unwrap_or(&named);
        let named = files::resolve(
            &folder,
            Path::new(<std::ffi::OsStr as OsStrExt>::from_bytes(named)),
        );
        if named == pointer {
            found.push(folder);
        }
    }
    Ok(found)
}

/// Work that neither `git status` nor the branch shows: an operation under way
/// (it may hold an autostash), or submodules, whose repositories live in the
/// registration and go with it.
fn hidden_work(registration: &Path) -> bool {
    crate::workspace_cleanup_preview::own_operations(registration).is_err()
}

/// Files Git was told not to look at (`--assume-unchanged`, `--skip-worktree`)
/// that are there, so an edit of one doesn't show in its status, and
/// repositories whose own commits only they hold: committed as links, or made
/// in a folder with tracked files, where the status doesn't show them. A sparse
/// checkout's absent files hide nothing.
fn hidden_files(checkout: &GitReader, path: &Path) -> Result<bool> {
    let (_, bytes, truncated) =
        checkout.status_bytes(&["ls-files", "-v", "-s", "-z"], INDEX_LIMIT)?;
    let mut folders = std::collections::BTreeSet::new();
    Ok(truncated
        || bytes.split(|b| *b == 0).any(|record| {
            // "<flag> <mode> <object> <stage>\t<path>"
            let Some(tab) = record.iter().position(|b| *b == b'\t') else {
                return !record.is_empty();
            };
            let name = Path::new(<std::ffi::OsStr as OsStrExt>::from_bytes(
                &record[tab + 1..],
            ));
            for folder in name.ancestors().skip(1) {
                if folder.as_os_str().is_empty() || !folders.insert(folder.to_owned()) {
                    break;
                }
                if fs::symlink_metadata(path.join(folder).join(".git")).is_ok() {
                    return true;
                }
            }
            let file = path.join(name);
            if record[2..].starts_with(b"160000") {
                return fs::symlink_metadata(file.join(".git")).is_ok();
            }
            (record[0] == b'S' || record[0].is_ascii_lowercase())
                && fs::symlink_metadata(file).is_ok()
        }))
}

/// A lock that isn't Noon's own: the user said to keep this worktree.
fn locked_by_user(registration: &Path) -> bool {
    match fs::read(registration.join("locked")) {
        Ok(reason) => reason != crate::workspace_cleanup_preview::RETAINED,
        Err(error) => error.kind() != std::io::ErrorKind::NotFound,
    }
}

/// What Git says of the files in `folder`, the workspace `named`; None when it
/// can't tell everything. Stored Git LFS content isn't a change, nor, with
/// `half`, a file that is gone.
fn files_status(
    checkout: &GitReader,
    common: &Path,
    folder: &Path,
    named: &Path,
    half: bool,
    deadline: Instant,
) -> Option<Vec<u8>> {
    if hidden_files(checkout, folder).ok()? {
        return None;
    }
    let (_, bytes, truncated) = checkout
        .status_bytes(
            &[
                "status",
                "--porcelain=v1",
                "-z",
                "--untracked-files=all",
                "--no-renames",
                "--ignore-submodules=none",
            ],
            STATUS_LIMIT,
        )
        .ok()?;
    if truncated {
        return None;
    }
    let modified = bytes.split(|b| *b == 0).any(|r| r.starts_with(b" M"));
    if !modified && !half {
        return Some(bytes);
    }
    let same = if modified {
        crate::workspace_cleanup_preview::lfs_unchanged(checkout, common, folder, named, deadline)
            .ok()?
    } else {
        Default::default()
    };
    let mut left = Vec::new();
    for record in bytes.split(|b| *b == 0).filter(|r| r.len() > 3) {
        if !(record.starts_with(b" M") && same.contains(&record[3..])
            || half && record.starts_with(b" D"))
        {
            left.extend_from_slice(record);
            left.push(0);
        }
    }
    Some(left)
}

fn digest(folder: bool, head: Option<&str>, status: &[u8]) -> String {
    let mut hash = Sha256::new();
    for part in [
        folder.to_string().as_bytes(),
        head.unwrap_or("-").as_bytes(),
        status,
    ] {
        hash.update((part.len() as u64).to_le_bytes());
        hash.update(part);
    }
    format!("{:x}", hash.finalize())
}

/// NL2: the `.gitignore` files an earlier version deleted from a half-deleted
/// workspace, written back from its index: without them its build output reads
/// as the user's files. Best effort; nothing that is there is replaced.
pub fn restore_ignore_files(session: &Session, repository: &Repository, data: &Path) {
    let deadline = Instant::now() + Duration::from_secs(20);
    let restored = own_path(session, data).and_then(|path| {
        if emptied(&path) || !folder_exists(&path)? {
            return Ok(());
        }
        let checkout = GitReader::until(&path, deadline)?;
        verify_identity(&checkout, repository.common())?;
        let deleted = checkout.bytes(&["ls-files", "--deleted", "-z"])?;
        let ignores: Vec<&std::ffi::OsStr> = deleted
            .split(|b| *b == 0)
            .map(<std::ffi::OsStr as OsStrExt>::from_bytes)
            .filter(|name| Path::new(name).file_name() == Some(".gitignore".as_ref()))
            .collect();
        for some in ignores.chunks(64) {
            let mut args: Vec<&std::ffi::OsStr> =
                ["checkout-index", "-q", "--"].map(AsRef::as_ref).to_vec();
            args.extend(some);
            checkout.os_bytes(&args)?;
        }
        Ok(())
    });
    if let Err(error) = restored {
        diag!("half-deleted workspace {}: {error:#}", session.id);
    }
}

/// Whether a half-deleted folder has only what no one made as work: nothing,
/// or what tools write by themselves. Its `.git` link went last.
fn emptied(path: &Path) -> bool {
    fs::read_dir(path).is_ok_and(|mut listed| {
        listed.all(|item| {
            item.is_ok_and(|item| {
                item.file_type().is_ok_and(|kind| kind.is_file())
                    && crate::workspace_cleanup_preview::litter(Path::new(&item.file_name()))
            })
        })
    })
}

/// Read-only: what this workspace holds that nothing else does. `half`: an
/// earlier version of Noon deleted some of its files, which aren't changes.
pub fn look(
    session: &Session,
    repository: Option<&Repository>,
    data: &Path,
    half: bool,
    deadline: Instant,
) -> Result<Loss> {
    let path = own_path(session, data)?;
    // What an interrupted deletion left of a folder holds nothing.
    let there = folder_exists(&path)?;
    let folder = there && !(half && emptied(&path));
    let repository = present(repository);
    let reference = format!("refs/heads/{}", session.branch);
    let root = repository.and_then(|r| GitReader::original_objects_until(r.root(), deadline).ok());
    let branch = root.as_ref().map(|r| commit(r, &reference));
    let unread = !matches!(branch, Some(Ok(_)));
    let tip = branch.and_then(Result::ok).flatten();
    let checkout = repository.filter(|_| folder).and_then(|r| {
        let reader = GitReader::until(&path, deadline).ok()?.whole_deadline();
        verify_identity(&reader, r.common()).ok()?;
        Some(reader)
    });
    let registered = repository.map(|r| registrations(r, &path));
    let hidden = match &registered {
        Some(Ok(found)) => found.iter().any(|r| hidden_work(r)),
        _ => true,
    };
    let head = match (&checkout, &registered) {
        (Some(checkout), _) => commit(checkout, "HEAD").ok().flatten(),
        // The folder is gone: a detached HEAD is still in the registration.
        (None, Some(Ok(found))) if !folder => found.iter().find_map(|r| {
            let head = fs::read_to_string(r.join("HEAD")).ok()?;
            let head = head.trim();
            (!head.starts_with("ref:")).then(|| head.to_owned())
        }),
        _ => None,
    };
    let commits = root.as_ref().and_then(|root| {
        // A folder whose own HEAD can't be read may hold commits no branch does.
        if unread || hidden || folder && head.is_none() {
            return None;
        }
        let tips: Vec<&str> = [tip.as_deref(), head.as_deref()]
            .into_iter()
            .flatten()
            .collect();
        if tips.is_empty() {
            return Some(0);
        }
        // Not `--all`: a commit only a stash still reaches is lost with the
        // branch, and this checkout's own HEAD keeps nothing.
        let exclude = format!("--exclude={}", session.branch);
        let mut args = vec!["rev-list", "--count"];
        args.extend(&tips);
        args.extend([
            "--not",
            exclude.as_str(),
            "--branches",
            "--remotes",
            "--tags",
        ]);
        let bytes = root.bytes(&args).ok()?;
        String::from_utf8(bytes).ok()?.trim().parse().ok()
    });
    let status = if folder {
        checkout.as_ref().filter(|_| !hidden).and_then(|checkout| {
            files_status(checkout, repository?.common(), &path, &path, half, deadline)
        })
    } else {
        Some(Vec::new())
    };
    let counts = status.as_ref().map(|bytes| {
        let mut changed = 0;
        let mut untracked = 0;
        for record in bytes.split(|b| *b == 0).filter(|r| r.len() > 3) {
            if &record[..2] != b"??" {
                changed += 1;
            } else if !crate::workspace_cleanup_preview::litter(Path::new(
                <std::ffi::OsStr as OsStrExt>::from_bytes(&record[3..]),
            )) {
                untracked += 1;
            }
        }
        (changed, untracked)
    });
    let digest = status
        .as_deref()
        .map(|status| digest(folder, head.as_deref(), status));
    let locked = matches!(&registered, Some(Ok(found)) if found.iter().any(|r| locked_by_user(r)));
    let state = [
        tip.clone().unwrap_or_else(|| "-".into()),
        commits.map_or("?".into(), |n| n.to_string()),
        digest.unwrap_or_else(|| "?".into()),
    ]
    .join(":");
    Ok(Loss {
        folder: there,
        commits,
        changed: counts.map(|c| c.0),
        untracked: counts.map(|c| c.1),
        state,
        unread,
        tip,
        head,
        locked,
    })
}

/// Whether what the user confirmed covers what is there now: the same branch
/// commit, no more commits to lose, and the same files. Something they were told
/// couldn't be read ("?") was confirmed as unknown. A folder that is gone (an
/// interrupted removal took it) has no files left to compare.
fn confirmed(expected: &str, loss: &Loss) -> bool {
    let part = |state: &str, n: usize| state.split(':').nth(n).unwrap_or("").to_owned();
    let asked: Option<u64> = part(expected, 1).parse().ok();
    part(expected, 0) == part(&loss.state, 0)
        && (part(expected, 1) == "?"
            || loss
                .commits
                .zip(asked)
                .is_some_and(|(now, asked)| now <= asked))
        && (!loss.folder
            || part(expected, 2) == "?"
            || part(expected, 2) == part(&loss.state, 2) && !part(expected, 2).is_empty())
}

/// What allows a workspace to go.
#[derive(Clone, Debug)]
pub enum Consent {
    /// The user was told what it holds (`Loss::state`) and confirmed.
    Told(String),
    /// A task the user removed: only while it holds nothing.
    Nothing,
    /// NL1: a finished task's workspace: only while its work is in this branch,
    /// and its commit is the one that was looked at.
    Merged { into: String, head: Option<String> },
}

/// How a finished workspace stands (NL1): the one test for "it holds nothing".
pub struct Standing {
    pub loss: Loss,
    /// The branch it was checked against.
    pub target: String,
    /// Why it stays, in a sentence's end ("it has 2 uncommitted files").
    pub kept: Option<String>,
}

/// Read-only: whether this workspace's work is all in `target`, a local branch
/// (None: the branch the project has checked out, else its main or master).
/// `merged_into` is where Noon last merged it.
pub fn standing(
    session: &Session,
    repository: &Repository,
    data: &Path,
    merged_into: Option<&str>,
    half: bool,
    deadline: Instant,
) -> Result<Standing> {
    repository.validate_directories()?;
    let root = GitReader::original_objects_until(repository.root(), deadline)?;
    let (target, _) = crate::workspace_cleanup_preview::target(
        &root,
        merged_into,
        &format!("refs/heads/{}", session.branch),
    )?;
    let loss = look(session, Some(repository), data, half, deadline)?;
    let kept = unmerged(&root, &loss, &target)?;
    Ok(Standing { loss, target, kept })
}

/// Why this work isn't all in `target`; None when it is.
fn unmerged(root: &GitReader, loss: &Loss, target: &str) -> Result<Option<String>> {
    if loss.locked {
        return Ok(Some(LOCKED.into()));
    }
    let (Some(changed), Some(untracked), Some(_)) = (loss.changed, loss.untracked, loss.commits)
    else {
        return Ok(Some(
            "Noon couldn't read everything Git knows about it".into(),
        ));
    };
    if changed + untracked > 0 {
        let files = changed + untracked;
        return Ok(Some(format!(
            "it has {files} uncommitted file{}",
            if files == 1 { "" } else { "s" }
        )));
    }
    for tip in [&loss.tip, &loss.head].into_iter().flatten() {
        let (outside, _, _) =
            root.status_bytes(&["merge-base", "--is-ancestor", tip, target], 4096)?;
        if outside {
            return Ok(Some(format!(
                "it has commits not merged into {}",
                target.trim_start_matches("refs/heads/")
            )));
        }
    }
    Ok(None)
}

const LOCKED: &str = "you locked it with git worktree lock";

/// The workspace's size on disk, for the user; None when it can't be measured.
pub fn size(session: &Session) -> Option<u64> {
    let deadline = Instant::now() + Duration::from_secs(120);
    let path = Path::new(&session.workspace);
    let usage = files::measure(path, Path::new(""), deadline, false).ok()?;
    Some(usage.bytes)
}

/// Why a workspace waits for a program to end; it is tried again soon.
pub const IN_USE: &str = "it is in use by ";

/// The programs using the workspace. Git's own file watcher (`core.fsmonitor`) runs for
/// as long as the folder is there: it is asked to end, as Git does for its worktrees.
fn holders(path: &Path) -> Result<Vec<(u32, String)>> {
    let using = || {
        crate::workspace_holders::using(path, 4)
            .context("Noon couldn't tell which programs use this workspace; nothing was deleted")
    };
    let found = using()?;
    if !found.iter().any(|(_, name)| name.starts_with("git")) {
        return Ok(found);
    }
    if let Ok(git) = GitReader::until(path, Instant::now() + Duration::from_secs(5)) {
        let _ = git.status_bytes(&["fsmonitor--daemon", "stop"], 4096);
    }
    using()
}

/// Everything that can refuse, before anything changes. Programs using it have
/// `patience` to end.
fn admit(target: &Target, data: &Path, patience: Duration, deadline: Instant) -> Result<Loss> {
    let session = &target.session;
    let path = own_path(session, data)?;
    // The slow checks first: what decides is read last, right before the rename.
    let folder = folder_exists(&path)?;
    if folder {
        files::holds_no_outside_worktree(&path, deadline)?;
    }
    if folder && target.unused {
        let until = Instant::now() + patience;
        let using = loop {
            let using = holders(&path)?;
            if using.is_empty() || Instant::now() >= until {
                break using;
            }
            std::thread::sleep(Duration::from_millis(250));
        };
        if !using.is_empty() {
            let names: Vec<String> = using.iter().map(|(p, n)| format!("{n} ({p})")).collect();
            let names = names.join(", ");
            if !matches!(target.consent, Consent::Told(_)) {
                bail!("Kept: {IN_USE}{names}");
            }
            bail!("This task's workspace is in use by {names}. Quit it, then remove the task again. Nothing was deleted.");
        }
    }
    let loss = look(
        session,
        target.repository.as_ref(),
        data,
        target.half,
        deadline,
    )?;
    match &target.consent {
        Consent::Told(expected) if loss.nothing() || confirmed(expected, &loss) => {}
        Consent::Told(_) => bail!("This task's work changed since you were asked; nothing was deleted. Remove it again to see what it holds now."),
        Consent::Nothing if loss.locked => bail!("Kept: {LOCKED}"),
        Consent::Nothing if loss.nothing() => {}
        Consent::Nothing => bail!("{KEPT}"),
        // Its folder went before an interruption: only the bookkeeping is left,
        // and a branch that holds work now is kept (`one`).
        Consent::Merged { .. } if !loss.folder => {}
        Consent::Merged { into, head } => {
            if *into == format!("refs/heads/{}", session.branch) {
                bail!("Kept: a task's branch is never merged into itself");
            }
            if head.is_some() && *head != loss.head {
                bail!("Kept: its commits changed since it was checked; refresh");
            }
            let repository = present(target.repository.as_ref())
                .context("The project's folder couldn't be found")?;
            let root = GitReader::original_objects_until(repository.root(), deadline)?;
            if let Some(why) = unmerged(&root, &loss, into)? {
                bail!("Kept: {why}");
            }
        }
    }
    Ok(loss)
}
/// The sweep's answer for a removed task that still holds work.
pub const KEPT: &str = "It holds work that isn't merged; delete it in Workspace Cleanup";

/// One workspace of a removal: the task's, or a copy's.
pub struct Target {
    pub session: Session,
    pub repository: Option<Repository>,
    pub consent: Consent,
    /// Refuse while a program uses it. Not for a Free whose user confirmed that
    /// their editors and terminals are closed.
    pub unused: bool,
    /// Asked last, right before the folder goes: `false` keeps it.
    pub wanted: Option<Wanted>,
    /// An earlier version of Noon deleted part of it (`look`).
    pub half: bool,
    /// Its project was removed from Noon: Noon's own files in the
    /// repository's `.git` go once no workspace is registered there.
    pub retiring: bool,
}

pub type Wanted = Arc<dyn Fn() -> bool + Send + Sync>;

pub struct Failure {
    pub error: anyhow::Error,
    /// Something was already deleted: the removal must be finished later.
    pub begun: bool,
}

/// Deletes every target's workspace, registration, ISO entry and branch, after
/// checking all of them. Repeating it after any interruption finishes it. The
/// notes say what was kept and why.
pub fn discard(targets: &[Target], data: &Path) -> std::result::Result<Vec<String>, Failure> {
    let mut begun = false;
    let mut notes = Vec::new();
    let result = (|| -> Result<()> {
        // Refused as a whole before the first one changes.
        for target in targets {
            // The user may have stopped the task a moment ago: what it ran is still ending.
            let patience = match target.consent {
                Consent::Told(_) => Duration::from_secs(5),
                _ => Duration::ZERO,
            };
            let deadline = Instant::now() + Duration::from_secs(120);
            admit(target, data, patience, deadline)?;
        }
        for target in targets {
            notes.extend(one(target, data, &mut begun)?);
        }
        Ok(())
    })();
    match result {
        Ok(()) => Ok(notes),
        Err(error) => Err(Failure { error, begun }),
    }
}

/// A folder renamed away and not judged again yet: `removing/checking-<task>`,
/// which `empty_trash` never deletes.
const ASIDE: &str = "checking-";

/// The workspace's reader and its registration, for `still`.
fn reader_of(
    repository: &Repository,
    path: &Path,
    deadline: Instant,
) -> Option<(GitReader, PathBuf)> {
    let registration = registrations(repository, path).ok()?.into_iter().next()?;
    let reader = GitReader::until(path, deadline).ok()?.whole_deadline();
    Some((reader, registration))
}

/// `reader` for a worktree whose folder was renamed to `folder`. Its Git folder
/// is named, so Git doesn't write the new place into it.
fn renamed(mut reader: GitReader, folder: &Path, git_dir: &Path) -> GitReader {
    for (option, path) in [("--git-dir", git_dir), ("--work-tree", folder)] {
        reader.overrides.push(option.into());
        reader.overrides.push(path.into());
    }
    reader.root = folder.to_owned();
    reader
}

/// Refuses when the folder, now at `aside`, isn't what was judged. What couldn't
/// be read then (the user confirmed that) isn't compared.
fn still(
    target: &Target,
    loss: &Loss,
    repository: Option<&Repository>,
    reader: Option<(GitReader, PathBuf)>,
    aside: &Path,
    deadline: Instant,
) -> Result<()> {
    let judged = loss.state.rsplit(':').next().unwrap_or("?");
    if judged == "?" || target.half && emptied(aside) {
        return Ok(());
    }
    let now = repository
        .zip(reader)
        .and_then(|(repository, (reader, registration))| {
            let reader = renamed(reader, aside, &registration);
            let named = Path::new(&target.session.workspace);
            let common = repository.common();
            let status = files_status(&reader, common, aside, named, target.half, deadline)?;
            let head = commit(&reader, "HEAD").ok()?;
            Some(digest(true, head.as_deref(), &status))
        });
    if now.as_deref() != Some(judged) {
        bail!("Kept: its files changed while Noon was about to delete it; nothing was deleted");
    }
    Ok(())
}

/// Puts a folder that was renamed away and not judged back where it was. What a
/// program wrote at its old place meanwhile goes into it, as a folder of its own.
fn put_back(data: &Path, id: &str) -> Result<()> {
    let aside = trash(data).join(format!("{ASIDE}{id}"));
    if fs::symlink_metadata(&aside).is_err() {
        return Ok(());
    }
    let path = data.join("workspaces").join(id);
    if folder_exists(&path)? && fs::symlink_metadata(path.join(".git")).is_err() {
        let written = format!("written-during-cleanup-{}", uuid::Uuid::new_v4());
        fs::rename(&path, aside.join(written))?;
    }
    fs::rename(&aside, &path).with_context(|| {
        format!(
            "Something else is at {}; this workspace is kept in {}",
            path.display(),
            aside.display()
        )
    })?;
    let _ = fs::remove_dir(trash(data));
    Ok(())
}

/// At the start: what a runtime killed between a rename and its judgement left.
pub fn put_back_all(data: &Path) {
    for item in fs::read_dir(trash(data)).into_iter().flatten().flatten() {
        let name = item.file_name();
        let Some(id) = name.to_str().and_then(|name| name.strip_prefix(ASIDE)) else {
            continue;
        };
        if uuid::Uuid::parse_str(id).is_ok() {
            if let Err(error) = put_back(data, id) {
                diag!("{error:#}");
            }
        }
    }
}

fn one(target: &Target, data: &Path, begun: &mut bool) -> Result<Option<String>> {
    let Target {
        session,
        repository,
        consent,
        retiring,
        wanted,
        ..
    } = target;
    let path = own_path(session, data)?;
    put_back(data, &session.id)?;
    let repository = present(repository.as_ref());
    // Held through the bookkeeping, so no creation, merge or cleanup of this
    // project sees half of it.
    let lock = repository
        .map(|r| r.locked_within(Duration::from_secs(60)))
        .transpose()?;
    let deadline = Instant::now() + Duration::from_secs(120);
    let loss = admit(target, data, Duration::ZERO, deadline)?;
    if loss.folder && wanted.as_ref().is_some_and(|wanted| !wanted()) {
        bail!("Kept: its freeing was called off");
    }
    if loss.folder {
        let reader = repository.and_then(|r| reader_of(r, &path, deadline));
        let trash = trash(data);
        fs::create_dir_all(&trash)?;
        let aside = trash.join(format!("{ASIDE}{}", session.id));
        fs::rename(&path, &aside)
            .with_context(|| format!("{} couldn't be deleted", path.display()))?;
        let mut to = trash.join(&session.id);
        if fs::symlink_metadata(&to).is_ok() {
            to = trash.join(format!("{}.{}", session.id, uuid::Uuid::new_v4()));
        }
        let gone = still(target, &loss, repository, reader, &aside, deadline)
            .and_then(|()| Ok(fs::rename(&aside, &to)?));
        if let Err(error) = gone {
            put_back(data, &session.id)?;
            return Err(error);
        }
        *begun = true;
    }
    let (Some(repository), Some(lock)) = (repository, lock) else {
        return Ok(Some(format!(
            "The project's folder couldn't be found. If it comes back, its repository still has the branch {} and a worktree record of this task.",
            session.branch
        )));
    };
    lock.validate_held()?;
    *begun |= forget_registration(repository, &path, deadline)?;
    let intent = OwnerIntent::capture(
        &session.id,
        &session.project_id,
        data,
        repository.root(),
        repository.common(),
    )?;
    match iso_code::restricted::forget_owned(&intent, || {
        lock.validate_held()?;
        repository.validate_lock()
    }) {
        Ok(_) => {}
        // Passing: tried again. Any other refusal means the entry isn't this
        // task's, and what isn't Noon's to delete can't keep the task.
        Err(error @ (WorktreeError::StateLockContention { .. } | WorktreeError::Io(_))) => {
            return Err(error.into())
        }
        Err(error) => diag!("removing task {}: ISO entry kept: {error}", session.id),
    }
    let kept = if loss.unread {
        Some("Noon couldn't read it".to_owned())
    } else if matches!(consent, Consent::Merged { .. }) && loss.commits != Some(0) {
        Some("it has commits that are nowhere else".to_owned())
    } else {
        forget_branch(repository, &session.branch, loss.tip.as_deref(), deadline)?
    };
    if *retiring {
        let _ = forget_repository(repository, Some(&lock));
    }
    Ok(kept.map(|why| format!("The branch {} was kept: {why}.", session.branch)))
}

/// The registration in the repository's `.git/worktrees` that names this
/// workspace, whatever Git called it. Nobody else's is touched.
fn forget_registration(
    repository: &Repository,
    workspace: &Path,
    deadline: Instant,
) -> Result<bool> {
    let worktrees = repository.common().join("worktrees");
    let mut removed = false;
    for folder in registrations(repository, workspace)? {
        removed |= files::remove_folder(
            &DirectoryIdentity::capture(&worktrees)?,
            folder.file_name().context("An unnamed registration")?,
            deadline,
        )?;
    }
    // As `git worktree prune` does: an empty registrations folder goes too.
    let _ = fs::remove_dir(&worktrees);
    Ok(removed)
}

/// Deletes the task's branch if it is still at `tip`; the reason it is kept
/// otherwise.
fn forget_branch(
    repository: &Repository,
    branch: &str,
    tip: Option<&str>,
    deadline: Instant,
) -> Result<Option<String>> {
    let root = GitReader::original_objects_until(repository.root(), deadline)?;
    if let Some(tip) = tip {
        let reference = format!("refs/heads/{branch}");
        let listing = root.bytes(&["worktree", "list", "--porcelain", "-z"])?;
        let checked_out = format!("branch {reference}");
        if listing
            .split(|b| *b == 0)
            .any(|field| field == checked_out.as_bytes())
        {
            return Ok(Some("it is checked out in another worktree".into()));
        }
        root.bytes(&["update-ref", "--no-deref", "-d", &reference, tip])?;
    }
    forget_branch_settings(&root, branch);
    Ok(None)
}

/// A pushed branch leaves its `[branch "…"]` settings in `.git/config` when
/// only its ref is deleted; `git branch -d` removes both. Best effort.
pub(crate) fn forget_branch_settings(root: &GitReader, branch: &str) {
    let section = format!("branch.{branch}");
    let _ = root.status_bytes(&["config", "--local", "--remove-section", &section], 4096);
}

/// Deletes what removals renamed away, without the project's lock. What can't
/// be deleted stays there for the next try.
pub fn empty_trash(data: &Path) {
    let trash = trash(data);
    let Ok(listed) = fs::read_dir(&trash) else {
        return;
    };
    for item in listed.flatten() {
        let name = item.file_name();
        let Some(id) = name.to_str().and_then(|n| n.get(..36)) else {
            continue;
        };
        if uuid::Uuid::parse_str(id).is_err() {
            continue;
        }
        let original = data.join("workspaces").join(id);
        let deadline = Instant::now() + Duration::from_secs(60 * 60);
        if let Err(error) = files::remove_discarded(&trash, &name, &original, deadline) {
            diag!("deleting a removed task's files ({id}): {error:#}");
        }
    }
    let _ = fs::remove_dir(&trash);
}

/// CL3: once no Atlas workspace is registered in a repository (by any Atlas),
/// remove the `atlas-iso` folder and `atlas-operation.lock` Atlas keeps in its
/// `.git`. Holds (or briefly takes) the operation lock; a waiter on the removed
/// lock file fails its identity check rather than sharing it. Returns whether
/// anything was removed; anything still registered keeps both.
pub(crate) fn forget_repository(repository: &Repository, held: Option<&StateLock>) -> Result<bool> {
    repository.validate_directories()?;
    let lock_path = repository.common().join("atlas-operation.lock");
    if fs::symlink_metadata(&lock_path).is_err()
        && fs::symlink_metadata(repository.common().join("atlas-iso")).is_err()
    {
        return Ok(false);
    }
    let acquired;
    let common = match held {
        Some(lock) => lock,
        None => {
            acquired =
                StateLock::acquire_present_checked(&lock_path, 300, || repository.validate_lock())?;
            &acquired
        }
    };
    common.validate_held()?;
    let removed_home =
        iso_code::restricted::remove_empty_home(&repository.common_identity(), || {
            common.validate_held()?;
            repository.validate_lock()
        })?;
    if !removed_home && fs::symlink_metadata(repository.common().join("atlas-iso")).is_ok() {
        return Ok(false);
    }
    common.validate_held()?;
    fs::remove_file(&lock_path)?;
    Ok(true)
}
