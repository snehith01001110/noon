//! WL4: a removed task leaves nothing behind. The user confirmed deleting the
//! task with whatever work it holds, after being told what that is (`look`), so
//! nothing here asks for a proof of merged work, as Workspace Cleanup does.
//! What goes: the workspace folder, its Git registration, its ISO entry, its
//! branch with the branch's settings, and (the caller's part) the task's record.
//!
//! What it never does: act on a folder that isn't `<data>/workspaces/<task>`,
//! follow a link, cross a mount, delete another repository's worktree kept in
//! an ignored folder, or delete work the user wasn't told about: the state they
//! saw is compared under the project's operation lock first.
//!
//! The folder is renamed into `<data>/removing` first, which is what decides:
//! before it nothing has changed; after it every step can be repeated, and a
//! large folder is deleted there without holding the project's lock.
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
    time::{Duration, Instant},
};

/// The metadata key of a confirmed removal that hasn't finished.
pub const INTENT: &str = "workspace_discard:";
const STATUS_LIMIT: usize = 16 * 1024 * 1024;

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
    /// `<branch commit>:<digest of all of the above and which files>`,
    /// compared before deleting.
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
fn commit(reader: &GitReader, name: &str) -> Option<String> {
    let name = format!("{name}^{{commit}}");
    let (missing, bytes, _) = reader
        .status_bytes(&["rev-parse", "--verify", "--quiet", &name], 4096)
        .ok()?;
    let oid = String::from_utf8(bytes).ok()?.trim().to_owned();
    (!missing && !oid.is_empty()).then_some(oid)
}

/// Read-only: what this workspace holds that nothing else does.
pub fn look(
    session: &Session,
    repository: Option<&Repository>,
    data: &Path,
    deadline: Instant,
) -> Result<Loss> {
    let path = own_path(session, data)?;
    let folder = folder_exists(&path)?;
    let repository = present(repository);
    let reference = format!("refs/heads/{}", session.branch);
    let root = repository.and_then(|r| GitReader::original_objects_until(r.root(), deadline).ok());
    let tip = root.as_ref().and_then(|r| commit(r, &reference));
    let checkout = repository.filter(|_| folder).and_then(|r| {
        let reader = GitReader::until(&path, deadline).ok()?.whole_deadline();
        verify_identity(&reader, r.common()).ok()?;
        Some(reader)
    });
    let head = checkout.as_ref().and_then(|c| commit(c, "HEAD"));
    let commits = root.as_ref().and_then(|root| {
        // A folder whose own HEAD can't be read may hold commits no branch does.
        if folder && head.is_none() {
            return None;
        }
        let tips: Vec<&str> = [tip.as_deref(), head.as_deref()]
            .into_iter()
            .flatten()
            .collect();
        if tips.is_empty() {
            return Some(0);
        }
        // `--single-worktree`: `--all` otherwise counts this very checkout's
        // HEAD as another place holding its commits.
        let exclude = format!("--exclude={reference}");
        let mut args = vec!["rev-list", "--count", "--single-worktree"];
        args.extend(&tips);
        args.extend(["--not", exclude.as_str(), "--all"]);
        let bytes = root.bytes(&args).ok()?;
        String::from_utf8(bytes).ok()?.trim().parse().ok()
    });
    let status = if folder {
        checkout.as_ref().and_then(|checkout| {
            let (_, bytes, truncated) = checkout
                .status_bytes(
                    &[
                        "status",
                        "--porcelain=v1",
                        "-z",
                        "--untracked-files=all",
                        "--no-renames",
                    ],
                    STATUS_LIMIT,
                )
                .ok()?;
            (!truncated).then_some(bytes)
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
    let mut hash = Sha256::new();
    for part in [
        folder.to_string().as_bytes(),
        tip.as_deref().unwrap_or("-").as_bytes(),
        head.as_deref().unwrap_or("-").as_bytes(),
        status.as_deref().unwrap_or(b"unknown"),
    ] {
        hash.update((part.len() as u64).to_le_bytes());
        hash.update(part);
    }
    Ok(Loss {
        folder,
        commits,
        changed: counts.map(|c| c.0),
        untracked: counts.map(|c| c.1),
        state: format!("{}:{:x}", tip.as_deref().unwrap_or("-"), hash.finalize()),
        tip,
    })
}

/// Everything that can refuse, before anything changes. `expected` is the state
/// the user confirmed; None deletes only what loses nothing.
fn admit(
    session: &Session,
    repository: Option<&Repository>,
    data: &Path,
    expected: Option<&str>,
    deadline: Instant,
) -> Result<Loss> {
    let path = own_path(session, data)?;
    let loss = look(session, repository, data, deadline)?;
    match expected {
        _ if loss.nothing() => {}
        Some(expected) if expected == loss.state => {}
        // The folder is gone (an interrupted removal took it): only the branch
        // is left to lose, and it is where it was when the user confirmed.
        Some(expected) if !loss.folder && expected.split(':').next() == loss.state.split(':').next() => {}
        Some(_) => bail!("This task's work changed since you were asked; nothing was deleted. Remove it again to see what it holds now."),
        None => bail!("{KEPT}"),
    }
    if loss.folder {
        files::holds_no_outside_worktree(&path, deadline)?;
        let using = crate::workspace_holders::using(&path, 4)
            .context("Noon couldn't tell which programs use this workspace; nothing was deleted")?;
        if !using.is_empty() {
            let names: Vec<String> = using.iter().map(|(p, n)| format!("{n} ({p})")).collect();
            bail!(
                "This task's workspace is in use by {}. Quit it, then remove the task again. Nothing was deleted.",
                names.join(", ")
            );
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
    pub expected: Option<String>,
    /// Its project was removed from Noon: Noon's own files in the
    /// repository's `.git` go once no workspace is registered there.
    pub retiring: bool,
}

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
            admit(
                &target.session,
                target.repository.as_ref(),
                data,
                target.expected.as_deref(),
                Instant::now() + Duration::from_secs(120),
            )?;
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

fn one(target: &Target, data: &Path, begun: &mut bool) -> Result<Option<String>> {
    let Target {
        session,
        repository,
        expected,
        retiring,
    } = target;
    let path = own_path(session, data)?;
    let repository = present(repository.as_ref());
    // Held through the bookkeeping, so no creation, merge or cleanup of this
    // project sees half of it.
    let lock = repository
        .map(|r| r.locked_within(Duration::from_secs(60)))
        .transpose()?;
    let deadline = Instant::now() + Duration::from_secs(120);
    let loss = admit(session, repository, data, expected.as_deref(), deadline)?;
    if loss.folder {
        let trash = trash(data);
        fs::create_dir_all(&trash)?;
        let mut to = trash.join(&session.id);
        if fs::symlink_metadata(&to).is_ok() {
            to = trash.join(format!("{}.{}", session.id, uuid::Uuid::new_v4()));
        }
        fs::rename(&path, &to)
            .with_context(|| format!("{} couldn't be deleted", path.display()))?;
        *begun = true;
    }
    let (Some(repository), Some(lock)) = (repository, lock) else {
        return Ok(None);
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
    let kept = forget_branch(repository, &session.branch, loss.tip.as_deref(), deadline)?;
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
    let listed = match fs::read_dir(&worktrees) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(false),
        other => other?,
    };
    let pointer = workspace.join(".git");
    let mut removed = false;
    for item in listed {
        let item = item?;
        let Ok(named) = fs::read(item.path().join("gitdir")) else {
            continue;
        };
        if named.strip_suffix(b"\n").unwrap_or(&named) != pointer.as_os_str().as_bytes() {
            continue;
        }
        removed |= files::remove_folder(
            &DirectoryIdentity::capture(&worktrees)?,
            &item.file_name(),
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
