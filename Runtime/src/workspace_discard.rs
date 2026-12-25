//! WL4: a removed task leaves nothing behind. The user confirmed deleting the
//! task with whatever work it holds, after being told what that is (`workspace_loss`), so
//! nothing here asks for a proof of merged work, as Workspace Cleanup does.
//! What goes: the workspace folder, its Git registration, its ISO entry, its
//! branch with the branch's settings, the records of worktrees made inside it
//! (NL4), and (the caller's part) the task's record.
//!
//! NL1: a finished task's merged workspace is freed the same way, its record
//! kept: nothing was confirmed, so it goes only while it holds nothing
//! (`Consent::Merged`), which is judged once, under the project's lock. What the
//! repository does meanwhile (a commit, a fetch, a `git status`) stops nothing.
//!
//! What it never does: act on a folder that isn't `<data>/workspaces/<task>`,
//! follow a link, cross a mount, or delete work the user wasn't told about: the
//! state they saw is compared under the project's operation lock first.
//!
//! The folder is renamed into `<data>/removing` first, which is what decides:
//! before it nothing has changed; after it every step can be repeated, and a
//! large folder is deleted there without holding the project's lock. A file saved
//! while it was being judged is caught there too: it is judged once more under a
//! name no program knows, and put back if anything differs.
use crate::{
    database::Session,
    repository_identity::Repository,
    review::GitReader,
    workspace_cleanup_files as files,
    workspace_loss::{self as loss, folder_exists, own_path, present, Loss, Made},
    workspace_nested as nested,
};
use anyhow::{bail, Context, Result};
use iso_code::{lock::StateLock, restricted::OwnerIntent, WorktreeError};
use std::{
    fs,
    os::unix::ffi::OsStrExt,
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};

/// The metadata key of a confirmed removal that hasn't finished.
pub const INTENT: &str = "workspace_discard:";

pub fn trash(data: &Path) -> PathBuf {
    data.join("removing")
}

/// Tests kill the runtime here, at each step of a removal (`test_nothing_left.py`).
pub(crate) fn step(_name: &str) {
    #[cfg(debug_assertions)]
    if std::env::var("ATLAS_TEST_DISCARD_DIE").is_ok_and(|at| at == _name) {
        std::process::abort();
    }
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
    // Also the watchers of the checkouts inside it.
    let deadline = Instant::now() + Duration::from_secs(20);
    let inside = nested::find(path, path, deadline).map_or(Vec::new(), |found| found.checkouts);
    for folder in std::iter::once(PathBuf::new()).chain(inside) {
        let soon = Instant::now() + Duration::from_secs(5);
        if let Ok(git) = GitReader::until(&path.join(folder), soon.min(deadline)) {
            let _ = git.status_bytes(&["fsmonitor--daemon", "stop"], 4096);
        }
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
    let repository = target.repository.as_ref();
    let loss = loss::look(session, repository, data, target.made, deadline)?;
    if let Some(mounted) = &loss.mounted {
        bail!(
            "Another volume is mounted in this task's workspace, at {}. Eject it, then remove the task. Nothing was deleted.",
            mounted.display()
        );
    }
    if let (Some(left), Some(tip)) = (&target.left, &loss.tip) {
        if left != tip && !matches!(target.consent, Consent::Told(_)) {
            bail!("Kept: somebody went on with its branch");
        }
    }
    match &target.consent {
        Consent::Told(expected) if loss.nothing() || loss.confirmed(expected) => {}
        Consent::Told(_) => bail!("This task's work changed since you were asked; nothing was deleted. Remove it again to see what it holds now."),
        Consent::Nothing if loss.locked => bail!("Kept: {}", loss::LOCKED),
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
            if let Some(kept) = loss.unmerged(&loss::project(repository, deadline)?, into)? {
                bail!("Kept: {}", kept.why);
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
    /// What its missing files say.
    pub made: Made,
    /// Where an earlier removal left its branch (`Left::tip`): at another commit it is
    /// somebody's, and goes only if the user says so.
    pub left: Option<String>,
}

pub type Wanted = Arc<dyn Fn() -> bool + Send + Sync>;

pub struct Failure {
    pub error: anyhow::Error,
    /// Something was already deleted: the removal must be finished later.
    pub begun: bool,
}

/// What a removal couldn't take: finished later (`repository_leftovers`), which needs to
/// know that it was this Noon's.
#[derive(Debug)]
pub struct Left {
    pub id: String,
    /// What was kept and why, for the user.
    pub note: Option<String>,
    /// The kept branch's commit: one that moved since is somebody's. Empty when the branch
    /// went; None when it couldn't be read.
    pub tip: Option<String>,
}

/// Deletes every target's workspace, registration, ISO entry and branch, after
/// checking all of them. Repeating it after any interruption finishes it.
pub fn discard(targets: &[Target], data: &Path) -> std::result::Result<Vec<Left>, Failure> {
    let mut begun = false;
    let mut left = Vec::new();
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
            left.extend(one(target, data, &mut begun)?);
        }
        Ok(())
    })();
    match result {
        Ok(()) => Ok(left),
        Err(error) => Err(Failure { error, begun }),
    }
}

/// A folder renamed away and not judged again yet: `removing/checking-<task>` (a stray's
/// name for a stray, `workspace_strays`),
/// which `empty_trash` never deletes.
pub(crate) const ASIDE: &str = "checking-";

/// Refuses when the folder, now at `aside`, isn't what was judged. What couldn't
/// be read then (the user confirmed that) isn't compared.
fn still(
    target: &Target,
    loss: &Loss,
    readers: Option<Vec<loss::Reader>>,
    aside: &Path,
    deadline: Instant,
) -> Result<()> {
    let Some(judged) = loss.files() else {
        return Ok(());
    };
    if target.made != Made::Whole && target.made.emptied(aside) {
        return Ok(());
    }
    let named = Path::new(&target.session.workspace);
    let now = readers
        .and_then(|readers| loss::read(readers, aside, named, target.made, deadline).ok())
        .map(|read| read.digest);
    if now.as_deref() != Some(judged) {
        bail!("Kept: its files changed while Noon was about to delete it; nothing was deleted");
    }
    Ok(())
}

/// Puts a folder that was renamed away and not judged back where it was. What a
/// program wrote at its old place meanwhile goes into it, as a folder of its own.
pub(crate) fn put_back(data: &Path, id: &str) -> Result<()> {
    let aside = trash(data).join(format!("{ASIDE}{id}"));
    if fs::symlink_metadata(&aside).is_err() {
        return Ok(());
    }
    let path = data.join("workspaces").join(id);
    if folder_exists(&path)? && fs::symlink_metadata(path.join(".git")).is_err() {
        let written = format!("written-during-cleanup-{}", crate::ids::Uuid::new_v4());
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
        if let Err(error) = put_back(data, id) {
            diag!("{error:#}");
        }
    }
}

/// The records of the worktrees inside a workspace, in other repositories too, while it
/// is being deleted: once its folder is gone nothing else names them.
fn records_note(data: &Path, id: &str) -> PathBuf {
    trash(data).join(format!("records-{id}"))
}
fn note_records(data: &Path, id: &str, records: &[PathBuf]) -> Result<()> {
    if records.is_empty() {
        return Ok(());
    }
    let mut listed = Vec::new();
    for record in records {
        listed.extend_from_slice(record.as_os_str().as_bytes());
        listed.push(0);
    }
    Ok(fs::write(records_note(data, id), listed)?)
}
fn noted_records(data: &Path, id: &str) -> Vec<PathBuf> {
    let listed = fs::read(records_note(data, id)).unwrap_or_default();
    let named = listed.split(|b| *b == 0).filter(|name| !name.is_empty());
    named
        .map(|name| PathBuf::from(<std::ffi::OsStr as OsStrExt>::from_bytes(name)))
        .collect()
}

fn one(target: &Target, data: &Path, begun: &mut bool) -> Result<Option<Left>> {
    let Target {
        session,
        repository,
        consent,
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
        let readers = repository.and_then(|r| loss::readers(r, &path, deadline).ok());
        let trash = trash(data);
        fs::create_dir_all(&trash)?;
        note_records(data, &session.id, &loss.records)?;
        let aside = trash.join(format!("{ASIDE}{}", session.id));
        fs::rename(&path, &aside)
            .with_context(|| format!("{} couldn't be deleted", path.display()))?;
        step("aside");
        let mut to = trash.join(&session.id);
        if fs::symlink_metadata(&to).is_ok() {
            to = trash.join(format!("{}.{}", session.id, crate::ids::Uuid::new_v4()));
        }
        let gone = still(target, &loss, readers, &aside, deadline)
            .and_then(|()| Ok(fs::rename(&aside, &to)?));
        if let Err(error) = gone {
            let _ = fs::remove_file(records_note(data, &session.id));
            put_back(data, &session.id)?;
            return Err(error);
        }
        *begun = true;
        step("renamed");
    }
    for record in noted_records(data, &session.id) {
        if !nested::is_inside(&record, &path) {
            continue;
        }
        if let Err(error) = nested::forget(&record, deadline) {
            diag!(
                "removing task {}: {} stays: {error:#}",
                session.id,
                record.display()
            );
        }
    }
    let _ = fs::remove_file(records_note(data, &session.id));
    let (Some(repository), Some(lock)) = (repository, lock) else {
        let note = format!(
            "The project's folder couldn't be found. If it comes back, Noon cleans up what is left of this task there (the branch {}), and asks first if that holds work.",
            session.branch
        );
        return Ok(Some(Left {
            id: session.id.clone(),
            note: Some(note),
            tip: None,
        }));
    };
    lock.validate_held()?;
    // Whatever Git called them, also those an interruption left.
    for (record, _) in nested::records(repository.common(), |checkout| checkout.starts_with(&path))?
    {
        *begun |= nested::forget(&record, deadline)?;
    }
    step("records");
    let intent = OwnerIntent::capture(
        &session.id,
        &session.project_id,
        data,
        repository.root(),
        repository.common(),
    )?;
    let entry = match iso_code::restricted::forget_owned(&intent, || {
        lock.validate_held()?;
        repository.validate_lock()
    }) {
        Ok(_) => None,
        // Passing: tried again. Any other refusal means that its owner isn't written as
        // this task: then only the folder it names says whose it is.
        Err(error @ (WorktreeError::StateLockContention { .. } | WorktreeError::Io(_))) => {
            return Err(error.into())
        }
        Err(error) => match forget_entry_of(repository, &path, &session.branch, &lock) {
            Ok(true) => None,
            Ok(false) => Some(error.into()),
            Err(why) => Some(why),
        },
    };
    if let Some(error) = &entry {
        diag!("removing task {}: ISO entry kept: {error:#}", session.id);
    }
    step("entry");
    let elsewhere = match (consent, &loss.tip) {
        (Consent::Merged { into, .. }, Some(tip)) if loss.commits != Some(0) => {
            loss::within(&loss::project(repository, deadline)?, tip, into)?
        }
        _ => true,
    };
    let kept = if loss.unread {
        Some("Noon couldn't read it".to_owned())
    } else if !elsewhere {
        Some("it has commits that are nowhere else".to_owned())
    } else {
        forget_branch(repository, &session.branch, loss.tip.as_deref(), deadline)?
    };
    step("branch");
    // NL7: with the last workspace, whether or not its project stays in Noon.
    if let Err(error) = forget_repository(repository, Some(&lock)) {
        diag!(
            "Noon's own files stay in {} for now: {error:#}",
            repository.common().display()
        );
    }
    Ok((kept.is_some() || entry.is_some()).then(|| Left {
        id: session.id.clone(),
        tip: match &kept {
            Some(_) => loss.tip,
            None => Some(String::new()),
        },
        note: kept.map(|why| format!("The branch {} was kept: {why}.", session.branch)),
    }))
}

/// NL9: drops the ISO entry of `path`, a workspace of this data folder that is gone,
/// whoever it says owned it: after a Mac was restored, or the data folder deleted by hand
/// and made again, it names folders and a project that aren't these. No other Noon can
/// have a workspace at this path. A state that ISO wouldn't touch stays as it is
/// (`repository_leftovers::state`): its general writer would lose what it can't read.
fn forget_entry_of(
    repository: &Repository,
    path: &Path,
    branch: &str,
    lock: &StateLock,
) -> Result<bool> {
    let home = repository.common().join("atlas-iso");
    if fs::symlink_metadata(path).is_ok() || !fs::symlink_metadata(&home)?.is_dir() {
        return Ok(false);
    }
    lock.validate_held()?;
    let state = crate::repository_leftovers::state(repository.common());
    let named = state.is_some_and(|state| {
        let entry = &state["active_worktrees"][branch];
        entry["path"].as_str().map(Path::new) == Some(path) && entry["branch"] == branch
    });
    if !named {
        return Ok(false);
    }
    // Of a runtime killed right here: no other writer is under this lock.
    let _ = fs::remove_file(home.join("state.json.tmp"));
    iso_code::state::with_state_timeout(repository.root(), Some(&home), 5000, |state| {
        state.active_worktrees.remove(branch);
        Ok(())
    })?;
    Ok(true)
}

/// The branches in use and the checkout that uses each: checked out, or, as Git's own
/// `branch -d` sees it, being rebased or bisected there with a detached HEAD.
pub(crate) fn used_branches(root: &GitReader, common: &Path) -> Result<Vec<(PathBuf, String)>> {
    let mut used = Vec::new();
    let mut add = |at: &Path, name: &str| {
        let name = name.trim();
        let name = name.strip_prefix("refs/heads/").unwrap_or(name);
        used.push((at.to_owned(), name.to_owned()));
    };
    let listing = root.bytes(&["worktree", "list", "--porcelain", "-z"])?;
    let mut at = PathBuf::new();
    for field in listing.split(|b| *b == 0) {
        if let Some(path) = field.strip_prefix(b"worktree ") {
            at = PathBuf::from(<std::ffi::OsStr as OsStrExt>::from_bytes(path));
        } else if let Some(name) = field.strip_prefix(b"branch ") {
            add(&at, &String::from_utf8_lossy(name));
        }
    }
    let mut folders = nested::records(common, |_| true)?;
    folders.push((common.to_owned(), PathBuf::new()));
    for (folder, at) in folders {
        for file in [
            "rebase-merge/head-name",
            "rebase-apply/head-name",
            "BISECT_START",
        ] {
            if let Ok(name) = fs::read_to_string(folder.join(file)) {
                add(&at, &name);
            }
        }
        let moved = fs::read_to_string(folder.join("rebase-merge/update-refs"));
        for name in moved.iter().flat_map(|text| text.lines()) {
            if name.starts_with("refs/heads/") {
                add(&at, name);
            }
        }
    }
    Ok(used)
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
        let used = used_branches(&root, repository.common())?;
        if used.iter().any(|(_, name)| name == branch) {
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
        if crate::ids::Uuid::parse_str(id).is_err() {
            continue;
        }
        let deadline = Instant::now() + Duration::from_secs(60 * 60);
        step("files");
        // A stray (NL8) can be a file or a link.
        let gone = match item.file_type() {
            Ok(kind) if !kind.is_dir() => fs::remove_file(item.path()).map_err(Into::into),
            _ => files::remove_discarded(&trash, &name, deadline).map(|_| ()),
        };
        if let Err(error) = gone {
            diag!("deleting a removed task's files ({id}): {error:#}");
        }
    }
    let _ = fs::remove_dir(&trash);
}

/// CL3, NL7: once no Atlas workspace is registered in a repository (by any Atlas),
/// remove the `atlas-iso` folder and `atlas-operation.lock` Atlas keeps in its
/// `.git`. Holds (or briefly takes) the operation lock; a waiter on the removed
/// lock file takes the next one (`operation_lock`). Returns whether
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
                crate::repository_identity::operation_lock(repository.common(), 300, || {
                    repository.validate_lock()
                })?;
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
