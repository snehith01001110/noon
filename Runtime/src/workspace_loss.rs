//! What deleting a workspace would lose: the one judgement for Remove, automatic
//! freeing and Workspace Cleanup (NL1). Reads only.
//!
//! NL4: nothing here gives up on a large workspace; a worktree made inside it is
//! judged with it (`workspace_nested`); work merged as a squash or a rebase is
//! merged; and what keeps a workspace is always named.
use crate::{
    database::Session,
    repository_identity::Repository,
    review::{verify_identity, GitReader},
    workspace_cleanup_files as files, workspace_cleanup_preview as cleanup,
    workspace_nested::{self as nested, Nested},
};
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeSet, HashSet},
    ffi::OsStr,
    fs,
    os::unix::ffi::OsStrExt,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

const STATUS_LIMIT: usize = 64 * 1024 * 1024;
const INDEX_LIMIT: usize = 256 * 1024 * 1024;

/// What a workspace's missing files say.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Made {
    /// Somebody deleted them.
    #[default]
    Whole,
    /// NL2: an earlier version of Noon deleted them.
    HalfDeleted,
    /// NL4: Git never wrote them: the workspace's creation failed, and no agent ran
    /// in it.
    Unfinished,
}
impl Made {
    /// Whether the folder has only what no one made as work: nothing, or what tools
    /// write by themselves. A half-deleted one lost its `.git` link last; an
    /// unfinished one got it first.
    pub fn emptied(self, path: &Path) -> bool {
        fs::read_dir(path).is_ok_and(|mut listed| {
            listed.all(|item| {
                item.is_ok_and(|item| {
                    let name = item.file_name();
                    item.file_type().is_ok_and(|kind| kind.is_file())
                        && (cleanup::litter(Path::new(&name))
                            || self == Made::Unfinished && name == ".git")
                })
            })
        })
    }
}

/// What deleting one workspace would lose. A count is None when it can't be
/// read (a broken checkout, a repository that is gone).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Loss {
    pub folder: bool,
    /// Commits on no other branch, remote branch or tag.
    pub commits: Option<u64>,
    /// Those only a worktree inside the workspace has.
    nested_commits: u64,
    pub changed: Option<u64>,
    pub untracked: Option<u64>,
    /// Why a count is None, in a sentence's end ("it has submodules").
    why: Option<String>,
    /// The branch's commit, when it has one.
    pub tip: Option<String>,
    /// The checkout's own commit.
    pub head: Option<String>,
    /// The user locked the worktree themselves (`git worktree lock`).
    pub locked: bool,
    /// The branch couldn't be read: whether it is there isn't known.
    pub unread: bool,
    /// Another volume is mounted in it, here.
    pub mounted: Option<PathBuf>,
    /// The records of the worktrees inside it, in their repositories.
    pub records: Vec<PathBuf>,
    /// `<branch commit>:<commits>:<digest of HEAD and which files>:<digest of what is
    /// staged where the folder is gone>`, "?" for what couldn't be read; compared
    /// before deleting (`confirmed`).
    pub state: String,
}
impl Loss {
    pub fn nothing(&self) -> bool {
        self.commits == Some(0)
            && self.changed == Some(0)
            && self.untracked == Some(0)
            && self.mounted.is_none()
    }
    pub fn json(&self, session: &Session) -> Value {
        json!({"session_id": session.id, "project_id": session.project_id, "folder": self.folder,
            "commits": self.commits, "changed_files": self.changed,
            "untracked_files": self.untracked, "state": self.state})
    }
    /// The branch's commit and the files: the same as long as nobody worked there,
    /// whatever other branches do meanwhile.
    pub fn holds(&self) -> String {
        let parts: Vec<&str> = self.state.split(':').collect();
        [parts[0], parts[2], parts[3]].join(":")
    }
    /// The digest of its files, unless they couldn't be read.
    pub fn files(&self) -> Option<&str> {
        self.state.split(':').nth(2).filter(|digest| *digest != "?")
    }
    /// Whether what the user confirmed covers what is there now: the same branch
    /// commit, no more commits to lose, and the same files. Something they were told
    /// couldn't be read ("?") was confirmed as unknown. A folder that is gone (an
    /// interrupted removal took it) has no files left to compare.
    pub fn confirmed(&self, expected: &str) -> bool {
        let part = |state: &str, n: usize| state.split(':').nth(n).unwrap_or("").to_owned();
        let asked: Option<u64> = part(expected, 1).parse().ok();
        part(expected, 0) == part(&self.state, 0)
            && (part(expected, 1) == "?"
                || self
                    .commits
                    .zip(asked)
                    .is_some_and(|(now, asked)| now <= asked))
            && (!self.folder
                || part(expected, 2) == "?"
                || part(expected, 2) == part(&self.state, 2) && !part(expected, 2).is_empty())
            // An earlier version's has three parts.
            && (!self.folder
                || part(expected, 3).is_empty()
                || part(expected, 3) == part(&self.state, 3))
    }
    /// Why this work isn't all in `target`, a branch of `root`; None when it is.
    pub fn unmerged(&self, root: &GitReader, target: &str) -> Result<Option<Kept>> {
        let kept = |code, why: String| Ok(Some(Kept { code, why }));
        if self.locked {
            return kept("worktree_locked", LOCKED.into());
        }
        if let Some(mounted) = &self.mounted {
            let at = mounted.display();
            return kept(
                "mounted",
                format!("another volume is mounted in it, at {at}"),
            );
        }
        let (Some(changed), Some(untracked), Some(_)) =
            (self.changed, self.untracked, self.commits)
        else {
            let why = self.why.clone();
            return kept("unreadable", why.unwrap_or_else(|| UNREADABLE.into()));
        };
        let files = changed + untracked;
        if files > 0 {
            let plural = if files == 1 { "" } else { "s" };
            return kept(
                "workspace_dirty",
                format!("it has {files} uncommitted file{plural}"),
            );
        }
        if self.nested_commits > 0 {
            let why = "a worktree inside it has commits that are nowhere else";
            return kept("unmerged_commits", why.into());
        }
        for tip in [&self.tip, &self.head].into_iter().flatten() {
            if !within(root, tip, target)? {
                let target = target.trim_start_matches("refs/heads/");
                let why = format!("it has commits not merged into {target}");
                return kept("unmerged_commits", why);
            }
        }
        Ok(None)
    }
}

/// Why a workspace stays: for the app, and in a sentence's end ("it has 2
/// uncommitted files").
#[derive(Clone, Debug)]
pub struct Kept {
    pub code: &'static str,
    pub why: String,
}

/// How a finished workspace stands (NL1): the one test for "it holds nothing".
pub struct Standing {
    pub loss: Loss,
    /// The branch it was checked against.
    pub target: String,
    pub kept: Option<Kept>,
}

pub const LOCKED: &str = "you locked it with git worktree lock";
const UNREADABLE: &str = "Git couldn't read it";

/// The task's own folder, or a refusal: only `<data>/workspaces/<task>`.
pub fn own_path(session: &Session, data: &Path) -> Result<PathBuf> {
    crate::ids::Uuid::parse_str(&session.id).context("Not a task's workspace")?;
    let path = data.join("workspaces").join(&session.id);
    if Path::new(&session.workspace) != path || session.branch != format!("atlas/{}", session.id) {
        bail!("This task's folder isn't one Noon made; nothing was deleted");
    }
    Ok(path)
}
pub fn folder_exists(path: &Path) -> Result<bool> {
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
/// The repository, unless it is gone or another one is in its place.
pub fn present(repository: Option<&Repository>) -> Option<&Repository> {
    repository.filter(|r| r.validate_directories().is_ok())
}
/// The project's repository, read for ancestry: a large merge takes its time.
pub fn project(repository: &Repository, deadline: Instant) -> Result<GitReader> {
    Ok(GitReader::original_objects_until(repository.root(), deadline)?.whole_deadline())
}
fn commit(reader: &GitReader, name: &str) -> Result<Option<String>> {
    let name = format!("{name}^{{commit}}");
    let (missing, bytes, _) =
        reader.status_bytes(&["rev-parse", "--verify", "--quiet", &name], 4096)?;
    let oid = String::from_utf8(bytes)?.trim().to_owned();
    Ok((!missing && !oid.is_empty()).then_some(oid))
}
fn count(reader: &GitReader, args: &[&str]) -> Option<u64> {
    let mut all = vec!["rev-list", "--count"];
    all.extend(args);
    let bytes = reader.bytes(&all).ok()?;
    String::from_utf8(bytes).ok()?.trim().parse().ok()
}

/// Whether `tip`'s work is in `target`: by ancestry, or as a squash or a rebase,
/// where merging it changes nothing. Commits that change nothing between them (one
/// and its revert) were never merged anywhere: they are still work. A merge that
/// changes nothing (the task took the target after its squash) has none of its own:
/// what it merged counts.
pub fn within(root: &GitReader, tip: &str, target: &str) -> Result<bool> {
    let mut left = vec![tip.to_owned()];
    let mut seen = HashSet::new();
    while let Some(tip) = left.pop() {
        if !seen.insert(tip.clone()) {
            continue;
        }
        let (outside, _, _) =
            root.status_bytes(&["merge-base", "--is-ancestor", &tip, target], 4096)?;
        if !outside {
            continue;
        }
        let (none, base, _) = root.status_bytes(&["merge-base", &tip, target], 4096)?;
        if none {
            return Ok(false);
        }
        let base = String::from_utf8(base)?.trim().to_owned();
        let (changed, _, _) = root.status_bytes(&["diff-tree", "--quiet", &base, &tip], 4096)?;
        if changed {
            if crate::branch_status::contained(root, &tip, target)? != Some(true) {
                return Ok(false);
            }
            continue;
        }
        let parents = root.text(&["rev-parse", &format!("{tip}^@")])?;
        let parents: Vec<String> = parents.split_whitespace().map(str::to_owned).collect();
        if parents.len() < 2 {
            return Ok(false);
        }
        left.extend(parents);
    }
    Ok(true)
}

/// What is staged in a worktree whose folder is gone (deleted, or moved away without
/// telling Git): only its record has it.
fn staged(repository: &Repository, record: &Path, deadline: Instant) -> Result<Vec<u8>> {
    if fs::symlink_metadata(record.join("index")).is_err() {
        return Ok(Vec::new());
    }
    let mut git = GitReader::until(repository.root(), deadline)?.whole_deadline();
    git.overrides.extend(["--git-dir".into(), record.into()]);
    let args = [
        "diff-index",
        "--cached",
        "--raw",
        "-z",
        "--no-renames",
        "HEAD",
    ];
    let (_, listed, truncated) = git.status_bytes(&args, STATUS_LIMIT)?;
    if truncated {
        bail!("Too many staged files to list");
    }
    Ok(listed)
}

/// Files Git was told not to look at (`--assume-unchanged`, `--skip-worktree`)
/// that are there, so an edit of one doesn't show in its status, and
/// repositories whose own commits only they hold: committed as links, or made
/// in a folder with tracked files, where the status doesn't show them. A sparse
/// checkout's absent files hide nothing. The answer says which.
fn hidden_files(checkout: &GitReader, path: &Path) -> Result<Option<String>> {
    let (_, bytes, truncated) =
        checkout.status_bytes(&["ls-files", "-v", "-s", "-z"], INDEX_LIMIT)?;
    if truncated {
        bail!("Too many files to list");
    }
    let repository = |at: &Path| {
        format!(
            "the folder {} in it is a repository of its own",
            at.display()
        )
    };
    let mut folders = HashSet::new();
    for record in bytes.split(|b| *b == 0).filter(|r| !r.is_empty()) {
        // "<flag> <mode> <object> <stage>\t<path>"
        let tab = record.iter().position(|b| *b == b'\t');
        let tab = tab.context("Unexpected Git listing")?;
        let name = Path::new(<OsStr as OsStrExt>::from_bytes(&record[tab + 1..]));
        for folder in name.ancestors().skip(1) {
            if folder.as_os_str().is_empty() || !folders.insert(folder.to_owned()) {
                break;
            }
            if fs::symlink_metadata(path.join(folder).join(".git")).is_ok() {
                return Ok(Some(repository(folder)));
            }
        }
        let file = path.join(name);
        if record[2..].starts_with(b"160000") {
            if fs::symlink_metadata(file.join(".git")).is_ok() {
                return Ok(Some(repository(name)));
            }
        } else if (record[0] == b'S' || record[0].is_ascii_lowercase())
            && fs::symlink_metadata(file).is_ok()
        {
            let name = name.display();
            return Ok(Some(format!("Git was told to ignore changes to {name}")));
        }
    }
    Ok(None)
}

/// A lock that isn't Noon's own: the user said to keep this worktree.
fn locked_by_user(record: &Path) -> bool {
    match fs::read(record.join("locked")) {
        Ok(reason) => reason != cleanup::RETAINED,
        Err(error) => error.kind() != std::io::ErrorKind::NotFound,
    }
}

/// One checkout to read: the workspace (`folder` is empty), or a worktree in it.
/// Its Git folder is named, so that Git, which writes a moved checkout's new place
/// into it, doesn't; it is read the same before and after the rename.
pub struct Reader {
    folder: PathBuf,
    git: GitReader,
    record: PathBuf,
    common: PathBuf,
}

/// Those of the workspace at `path`, itself last: its files are judged last.
pub fn readers(
    repository: &Repository,
    path: &Path,
    deadline: Instant,
) -> Result<Vec<Reader>, String> {
    let found = nested::find(path, path, deadline).map_err(|error| format!("{error:#}"))?;
    readers_of(repository, path, &found.nested, deadline)
}
fn readers_of(
    repository: &Repository,
    path: &Path,
    nested: &[Nested],
    deadline: Instant,
) -> Result<Vec<Reader>, String> {
    let open = |folder: &Path, record: PathBuf, common: &Path| {
        // Joined with nothing, a path ends in a slash.
        let at = if folder.as_os_str().is_empty() {
            path.to_owned()
        } else {
            path.join(folder)
        };
        let git = GitReader::until(&at, deadline).ok()?.whole_deadline();
        verify_identity(&git, common).ok()?;
        Some(Reader {
            folder: folder.to_owned(),
            git,
            record,
            common: common.to_owned(),
        })
    };
    let mut readers = Vec::new();
    for Nested { folder, record } in nested {
        let shown = folder.display();
        let Some((record, common)) = record else {
            return Err(format!(
                "the folder {shown} in it belongs to another repository"
            ));
        };
        readers.push(
            open(folder, record.clone(), common)
                .ok_or_else(|| format!("Git couldn't read the worktree {shown} in it"))?,
        );
    }
    let own = nested::records(repository.common(), |at| at == path);
    let own = own.ok().and_then(|own| own.into_iter().next());
    readers.push(
        own.and_then(|(record, _)| open(Path::new(""), record, repository.common()))
            .ok_or(UNREADABLE)?,
    );
    Ok(readers)
}

/// What the checkouts of one workspace hold.
pub struct Read {
    pub digest: String,
    changed: u64,
    untracked: u64,
    head: Option<String>,
    /// The worktrees' commits, by the repository they belong to.
    nested: Vec<(PathBuf, String)>,
}

/// Reads them in the folder `at`, the workspace `named`; or says why it can't.
pub fn read(
    readers: Vec<Reader>,
    at: &Path,
    named: &Path,
    made: Made,
    deadline: Instant,
) -> Result<Read, String> {
    let found = nested::find(at, named, deadline).map_err(|error| format!("{error:#}"))?;
    let inside: Vec<PathBuf> = found.nested.into_iter().map(|n| n.folder).collect();
    if !inside
        .iter()
        .eq(readers.iter().map(|r| &r.folder).take(readers.len() - 1))
    {
        return Err("its worktrees changed while it was read".into());
    }
    let mut read = Read {
        digest: String::new(),
        changed: 0,
        untracked: 0,
        head: None,
        nested: Vec::new(),
    };
    let mut parts: Vec<Vec<u8>> = Vec::new();
    for reader in readers {
        let Reader {
            folder,
            mut git,
            record,
            common,
        } = reader;
        let main = folder.as_os_str().is_empty();
        let (at, named) = if main {
            (at.to_owned(), named.to_owned())
        } else {
            (at.join(&folder), named.join(&folder))
        };
        // A file saved with its old size and time is still seen.
        for setting in ["core.trustctime=true", "core.checkStat=default"] {
            git.overrides.extend(["-c".into(), setting.into()]);
        }
        for (option, path) in [("--git-dir", &record), ("--work-tree", &at)] {
            git.overrides.push(option.into());
            git.overrides.push(path.into());
        }
        git.root = at.clone();
        let made = if main { made } else { Made::Whole };
        if let Some(why) = cleanup::unfinished(&record).filter(|_| made != Made::Unfinished) {
            return Err(why.into());
        }
        let head = commit(&git, "HEAD").ok().flatten();
        let head = head.ok_or("Git couldn't read its commit")?;
        let nested: Vec<&Path> = inside
            .iter()
            .filter_map(|n| n.strip_prefix(&folder).ok())
            .filter(|n| !n.as_os_str().is_empty())
            .collect();
        let place = Place {
            git: &git,
            common: &common,
            at: &at,
            named: &named,
            nested: &nested,
        };
        let status = status(&place, made, &head, deadline)?;
        for record in status.split(|b| *b == 0).filter(|r| r.len() > 3) {
            if &record[..2] != b"??" {
                read.changed += 1;
            } else if !cleanup::litter(Path::new(<OsStr as OsStrExt>::from_bytes(&record[3..]))) {
                read.untracked += 1;
            }
        }
        if main {
            parts.splice(0..0, [b"true".to_vec(), head.clone().into_bytes(), status]);
            read.head = Some(head);
        } else {
            parts.extend([
                folder.as_os_str().as_bytes().to_vec(),
                head.clone().into_bytes(),
                status,
            ]);
            read.nested.push((common, head));
        }
    }
    read.digest = digest(&parts);
    Ok(read)
}

struct Place<'a> {
    git: &'a GitReader,
    common: &'a Path,
    at: &'a Path,
    named: &'a Path,
    nested: &'a [&'a Path],
}

/// What Git says of the files there. Stored Git LFS content isn't a change, a
/// worktree inside is judged by itself, and what Noon deleted, or Git never wrote,
/// isn't missing.
fn status(place: &Place, made: Made, head: &str, deadline: Instant) -> Result<Vec<u8>, String> {
    let failed = |_| UNREADABLE.to_owned();
    let index = match made {
        // Its index was never written, or not whole.
        Made::Unfinished => Some(place.git.tree_index(head).map_err(failed)?),
        _ => {
            if let Some(why) = hidden_files(place.git, place.at).map_err(failed)? {
                return Err(why);
            }
            None
        }
    };
    let env: Vec<(&str, &OsStr)> = index
        .iter()
        .map(|(_, index)| ("GIT_INDEX_FILE", index.as_os_str()))
        .collect();
    let args = [
        "status",
        "--porcelain=v1",
        "-z",
        "--untracked-files=all",
        "--no-renames",
        "--ignore-submodules=none",
    ];
    let (_, bytes, truncated) = place
        .git
        .run_with(&args, STATUS_LIMIT, None, &env)
        .map_err(failed)?;
    if truncated {
        return Err("it has more changed files than Noon can list".into());
    }
    let same = if bytes.split(|b| *b == 0).any(|r| r.starts_with(b" M")) {
        cleanup::lfs_unchanged(
            place.git,
            place.common,
            place.at,
            place.named,
            &env,
            deadline,
        )
        .map_err(failed)?
    } else {
        BTreeSet::new()
    };
    let mut left = Vec::new();
    for record in bytes.split(|b| *b == 0).filter(|r| r.len() > 3) {
        let name = &record[3..];
        let folder = name.strip_suffix(b"/").unwrap_or(name);
        if !(record.starts_with(b" M") && same.contains(name)
            || made != Made::Whole && record.starts_with(b" D")
            || record.starts_with(b"??")
                && place
                    .nested
                    .iter()
                    .any(|n| n.as_os_str().as_bytes() == folder))
        {
            left.extend_from_slice(record);
            left.push(0);
        }
    }
    Ok(left)
}

fn digest(parts: &[Vec<u8>]) -> String {
    let mut hash = Sha256::new();
    for part in parts {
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
        if Made::HalfDeleted.emptied(&path) || !folder_exists(&path)? {
            return Ok(());
        }
        let checkout = GitReader::until(&path, deadline)?;
        verify_identity(&checkout, repository.common())?;
        let deleted = checkout.bytes(&["ls-files", "--deleted", "-z"])?;
        let ignores: Vec<&OsStr> = deleted
            .split(|b| *b == 0)
            .map(<OsStr as OsStrExt>::from_bytes)
            .filter(|name| Path::new(name).file_name() == Some(".gitignore".as_ref()))
            .collect();
        for some in ignores.chunks(64) {
            let mut args: Vec<&OsStr> = ["checkout-index", "-q", "--"].map(AsRef::as_ref).to_vec();
            args.extend(some);
            checkout.os_bytes(&args)?;
        }
        Ok(())
    });
    if let Err(error) = restored {
        diag!("half-deleted workspace {}: {error:#}", session.id);
    }
}

/// Read-only: what this workspace holds that nothing else does.
pub fn look(
    session: &Session,
    repository: Option<&Repository>,
    data: &Path,
    made: Made,
    deadline: Instant,
) -> Result<Loss> {
    let path = own_path(session, data)?;
    // What an interrupted deletion or creation left of a folder holds nothing.
    let there = folder_exists(&path)?;
    let folder = there && !(made != Made::Whole && made.emptied(&path));
    let repository = present(repository);
    let root = repository.and_then(|r| project(r, deadline).ok());
    // The slow part first; the workspace's own files, its branch and commits last.
    let (nested, mounted, mut why) = if folder {
        match nested::find(&path, &path, deadline) {
            Ok(found) => (found.nested, found.mounted, None),
            Err(error) => (Vec::new(), None, Some(format!("{error:#}"))),
        }
    } else {
        Default::default()
    };
    // Every worktree at or in the workspace, also one whose folder is gone.
    let records = repository.map(|r| nested::records(r.common(), |at| at.starts_with(&path)));
    let records = match records {
        Some(Ok(records)) => records,
        _ => {
            why.get_or_insert_with(|| "Noon couldn't read its project's repository".into());
            Vec::new()
        }
    };
    let read = match (folder, repository) {
        (true, Some(repository)) if why.is_none() => {
            readers_of(repository, &path, &nested, deadline)
                .and_then(|readers| read(readers, &path, &path, made, deadline))
                .map_err(|error| why = Some(error))
                .ok()
        }
        _ => None,
    };
    let mut others = Vec::new();
    let mut tips = Vec::new();
    for (common, head) in read.iter().flat_map(|read| &read.nested) {
        if repository.is_some_and(|r| r.common() == common) {
            tips.push(head.clone());
        } else {
            others.push((common.clone(), head.clone()));
        }
    }
    let mut head = read.as_ref().and_then(|read| read.head.clone());
    // Staged where only a record of a folder that is gone has it.
    let mut lost: Vec<Vec<u8>> = Vec::new();
    for (record, at) in &records {
        // Without its folder a detached HEAD is still in the record.
        if folder && *at == path || nested.iter().any(|n| path.join(&n.folder) == *at) {
            continue;
        }
        if made != Made::Unfinished {
            why = why.or(cleanup::unfinished(record).map(str::to_owned));
        }
        if *at != path || !there && made == Made::Whole {
            let own = Path::new("its own workspace");
            let inside = at.strip_prefix(&path).unwrap_or(at);
            let inside = files::short(if inside.as_os_str().is_empty() {
                own
            } else {
                inside
            });
            if fs::symlink_metadata(at).is_ok_and(|meta| meta.is_dir()) {
                // Its files are there, and Git can't tell what they are.
                why.get_or_insert_with(|| {
                    format!("the worktree {inside} in it lost its .git file")
                });
            } else {
                match repository.map(|r| staged(r, record, deadline)) {
                    Some(Ok(files)) if files.is_empty() => {}
                    Some(Ok(files)) => lost.push(files),
                    _ => {
                        why.get_or_insert_with(|| {
                            format!("Noon couldn't read what is staged in {inside}")
                        });
                    }
                }
            }
        }
        let Ok(detached) = fs::read_to_string(record.join("HEAD")) else {
            continue;
        };
        let detached = detached.trim();
        // Zeros: Git was still creating it.
        if detached.starts_with("ref:") || detached.bytes().all(|b| b == b'0') {
            continue;
        }
        if *at == path {
            head = Some(detached.to_owned());
        } else {
            tips.push(detached.to_owned());
        }
    }
    let reference = format!("refs/heads/{}", session.branch);
    let branch = root.as_ref().map(|r| commit(r, &reference));
    let unread = !matches!(branch, Some(Ok(_)));
    let tip = branch.and_then(Result::ok).flatten();
    let commits = root
        .as_ref()
        .filter(|_| !unread && why.is_none())
        .and_then(|root| {
            // Not `--all`: a commit only a stash still reaches is lost with the
            // branch, and this checkout's own HEAD keeps nothing.
            let exclude = format!("--exclude={}", session.branch);
            let kept = [exclude.as_str(), "--branches", "--remotes", "--tags"];
            let own: Vec<&str> = [&tip, &head]
                .into_iter()
                .flatten()
                .map(String::as_str)
                .collect();
            let only = |tips: &[&str], but: &[&str]| {
                if tips.is_empty() {
                    return Some(0);
                }
                count(root, &[tips, &["--not"], but, &kept].concat())
            };
            let tips: Vec<&str> = tips.iter().map(String::as_str).collect();
            let mut nested = only(&tips, &own)?;
            for (common, head) in &others {
                let git = GitReader::original_objects_until(common, deadline)
                    .ok()?
                    .whole_deadline();
                nested += count(&git, &[head, "--not", "--branches", "--remotes", "--tags"])?;
            }
            Some((only(&own, &[])? + nested, nested))
        });
    if commits.is_none() {
        why.get_or_insert_with(|| "Noon couldn't read its commits".into());
    }
    // ":<modes> <objects> <status> NUL <path> NUL"
    let staged = lost.iter().flatten().filter(|b| **b == 0).count() as u64 / 2;
    let counts = if folder {
        read.as_ref()
            .map(|read| (read.changed + staged, read.untracked))
    } else {
        Some((staged, 0))
    };
    let files = match &read {
        Some(read) => read.digest.clone(),
        None if folder => "?".into(),
        None => digest(&[
            b"false".to_vec(),
            head.as_deref().unwrap_or("-").as_bytes().to_vec(),
            Vec::new(),
        ]),
    };
    // Git itself locks a worktree it is still creating.
    let locked = made != Made::Unfinished
        && (records.iter().map(|(record, _)| record))
            .chain(
                nested
                    .iter()
                    .filter_map(|n| n.record.as_ref().map(|r| &r.0)),
            )
            .any(|record| locked_by_user(record));
    let state = [
        tip.clone().unwrap_or_else(|| "-".into()),
        commits.map_or("?".into(), |(n, _)| n.to_string()),
        files,
        if lost.is_empty() {
            "-".into()
        } else {
            digest(&lost)
        },
    ]
    .join(":");
    Ok(Loss {
        folder: there,
        commits: commits.map(|c| c.0),
        nested_commits: commits.map_or(0, |c| c.1),
        changed: counts.map(|c| c.0),
        untracked: counts.map(|c| c.1),
        why,
        state,
        unread,
        tip,
        head,
        locked,
        mounted,
        records: nested
            .into_iter()
            .filter_map(|n| n.record)
            .map(|r| r.0)
            .collect(),
    })
}

/// Read-only: whether this workspace's work is all in `target`, a local branch
/// (None: the branch the project has checked out, else its main or master).
/// `merged_into` is where Noon last merged it.
pub fn standing(
    session: &Session,
    repository: &Repository,
    data: &Path,
    merged_into: Option<&str>,
    made: Made,
    deadline: Instant,
) -> Result<Standing> {
    repository.validate_directories()?;
    let root = project(repository, deadline)?;
    let own = format!("refs/heads/{}", session.branch);
    let (target, _) = cleanup::target(&root, merged_into, &own)?;
    let loss = look(session, Some(repository), data, made, deadline)?;
    let kept = loss.unmerged(&root, &target)?;
    Ok(Standing { loss, target, kept })
}

/// The workspace's size on disk, for the user; None when it can't be measured.
pub fn size(session: &Session, patience: Duration) -> Option<u64> {
    let usage = files::measure(Path::new(&session.workspace), Instant::now() + patience).ok()?;
    Some(usage.bytes)
}
