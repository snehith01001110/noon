//! GP1: the user's own Git writes in a task's workspace (`session.git.stage`,
//! `session.git.discard`, `session.git.commit`). They run off the control
//! loop on a worker of their own, one per task at a time, as the user's Git:
//! their configuration, filters, hooks and signing, with the login shell's
//! environment (PATH, `SSH_AUTH_SOCK`, GPG agent variables), and never a
//! terminal or an editor. Merge and Push semantics are unchanged: nothing here
//! touches another branch or a remote.
use crate::{
    database::Session,
    review::{self, GitReader},
};
use anyhow::{bail, Context, Result};

use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    ffi::{CString, OsStr},
    io::Read,
    os::unix::ffi::OsStrExt,
    path::{Path, PathBuf},
    process::{Command, ExitStatus},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

/// Paths in one stage or discard request.
pub const PATHS_LIMIT: usize = 2000;
/// A commit message, in bytes. A request frame is 64 KiB, so a message must
/// fit one with room for JSON escaping (as a task's instructions do).
pub const MESSAGE_LIMIT: usize = crate::protocol::INSTRUCTIONS_LIMIT;
/// The output tail a reply carries.
pub(crate) const OUTPUT_LIMIT: usize = 64 * 1024;
/// How long a stage or discard may run (filters such as Git LFS's).
const DEADLINE: Duration = Duration::from_secs(60);
/// How long a commit may run: hook frameworks' first runs install their
/// tools and can take minutes. Merge allows the same.
const COMMIT_DEADLINE: Duration = crate::merge::DEADLINE;
/// How a write that overran or was cancelled is stopped: SIGINT to its
/// process group, as Ctrl-C in Terminal (Git removes its locks; pre-commit
/// and lint-staged put back the unstaged changes they set aside), then
/// SIGTERM, then SIGKILL, each after its grace if anything of the group is
/// still running.
#[derive(Clone, Copy)]
pub(crate) struct Stop {
    pub(crate) interrupt: Duration,
    pub(crate) terminate: Duration,
}
pub(crate) const STOP: Stop = Stop {
    interrupt: Duration::from_secs(5),
    terminate: Duration::from_secs(2),
};
/// How long background processes a hook left holding the output pipe are
/// waited for once Git has exited.
const OUTPUT_GRACE: Duration = Duration::from_secs(2);
/// Git reads before and after a write.
const READ_SECONDS: u64 = 10;

/// Variables from the login environment that would point Git at another
/// repository, index or object store, or change how pathspecs are read.
/// Everything else the profile sets (identity, `GIT_SSH_COMMAND`, config
/// overrides) applies as it does in Terminal.
const REDIRECTING: [&str; 14] = [
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_INDEX_FILE",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_COMMON_DIR",
    "GIT_NAMESPACE",
    "GIT_PREFIX",
    "GIT_QUARANTINE_PATH",
    "GIT_LITERAL_PATHSPECS",
    "GIT_GLOB_PATHSPECS",
    "GIT_NOGLOB_PATHSPECS",
    "GIT_ICASE_PATHSPECS",
    "GIT_OPTIONAL_LOCKS",
];

fn deadline(normal: Duration) -> Duration {
    // Test-only: lets the suite reach `hook_timeout` quickly. Debug builds only.
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_TEST_COMMIT_DEADLINE_MS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        return Duration::from_millis(ms.max(100));
    }
    normal
}

/// What a stopped hook framework may have left: pre-commit and lint-staged set
/// unstaged changes aside while hooks run and put them back when interrupted.
const SET_ASIDE: &str = "If a hook framework had set your unstaged changes aside, it is asked to put them back first; if any are missing, look for pre-commit's patch in ~/.cache/pre-commit or a lint-staged backup in `git stash list`.";

fn login_value(name: &str) -> Option<String> {
    crate::login_env::environment()?
        .into_iter()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value)
}

/// A variable as the user's Git sees it: inherited `GIT_*` variables are
/// removed, so those come from the login environment only.
pub(crate) fn user_variable(name: &str) -> Option<String> {
    if REDIRECTING.contains(&name) {
        return None;
    }
    login_value(name)
        .or_else(|| {
            (!name.starts_with("GIT_"))
                .then(|| std::env::var(name).ok())
                .flatten()
        })
        .filter(|value| !value.trim().is_empty())
}

/// Git as the user runs it in Terminal: merge's environment (inherited `GIT_*`
/// removed, no terminal prompt, no editor, stdin null, a process group of its
/// own) plus the login shell's environment, without variables that redirect
/// the repository. Waits for the login environment (at most its deadline);
/// only workers call this.
pub fn user_git(dir: &Path) -> Command {
    let mut command = crate::merge::user_command("/usr/bin/git");
    for (name, value) in crate::login_env::environment().into_iter().flatten() {
        if !REDIRECTING.contains(&name.as_str()) {
            command.env(name, value);
        }
    }
    command
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_EDITOR", "true")
        .env("GIT_SEQUENCE_EDITOR", "true")
        .env("GIT_MERGE_AUTOEDIT", "no")
        .current_dir(dir)
        .arg("-C")
        .arg(dir);
    command
}

/// One write, validated on the control loop before any file or Git access.
#[derive(Debug)]
pub enum Operation {
    Stage { paths: Vec<Vec<u8>>, unstage: bool },
    Discard { paths: Vec<Vec<u8>> },
    Commit { message: String, skip_hooks: bool },
}

/// A reply that changed nothing (`result: refused`).
pub fn refused(reason: &str, detail: impl Into<String>) -> Value {
    json!({"result":"refused","reason":reason,"detail":detail.into()})
}

fn failed(reason: &str, detail: impl Into<String>, ran: &Ran) -> Value {
    json!({"result":"failed","reason":reason,"detail":detail.into(),
        "output":ran.output,"output_truncated":ran.truncated})
}

fn display(raw: &[u8]) -> String {
    String::from_utf8_lossy(raw).into_owned()
}

/// Decodes `paths` ids (a Files id, or a Changes id with its `untracked:`
/// prefix); the first bad one refuses the whole request.
fn decode_paths(value: &Value) -> Result<std::result::Result<Vec<Vec<u8>>, Value>> {
    let ids = value
        .as_array()
        .context("paths must be an array of file ids")?;
    if ids.is_empty() {
        bail!("paths must name at least one file");
    }
    if ids.len() > PATHS_LIMIT {
        bail!("At most {PATHS_LIMIT} paths per request");
    }
    let mut seen = BTreeSet::new();
    let mut paths = Vec::new();
    for (index, id) in ids.iter().enumerate() {
        let id = id.as_str().context("paths must be an array of file ids")?;
        let bare = id.strip_prefix("untracked:").unwrap_or(id);
        match crate::files::decode_id(bare) {
            Ok(raw) => {
                if seen.insert(raw.clone()) {
                    paths.push(raw);
                }
            }
            Err(error) => {
                return Ok(Err(refused(
                    "path_invalid",
                    format!(
                        "Path {} is not a file in the workspace: {error:#}",
                        index + 1
                    ),
                )))
            }
        }
    }
    Ok(Ok(paths))
}

impl Operation {
    /// The task and the operation a request names; the inner error is a
    /// `path_invalid` refusal. Malformed parameters are errors.
    pub fn parse(
        method: &str,
        params: &Value,
    ) -> Result<(String, std::result::Result<Self, Value>)> {
        let object = params.as_object().context("params must be an object")?;
        let allowed: &[&str] = match method {
            "session.git.stage" => &["id", "paths", "unstage"],
            "session.git.discard" => &["id", "paths", "confirmed"],
            "session.git.commit" => &["id", "message", "skip_hooks"],
            _ => bail!("unknown method: {method}"),
        };
        if let Some(key) = object.keys().find(|k| !allowed.contains(&k.as_str())) {
            bail!("unknown field `{key}`");
        }
        let id = params["id"].as_str().context("missing id")?.to_owned();
        crate::protocol::nonempty(&id, "session id", 128)?;
        let flag = |name: &str| -> Result<bool> {
            match &params[name] {
                Value::Null => Ok(false),
                Value::Bool(value) => Ok(*value),
                _ => bail!("{name} must be a Boolean"),
            }
        };
        let operation = match method {
            "session.git.stage" => {
                let unstage = flag("unstage")?;
                decode_paths(&params["paths"])?.map(|paths| Self::Stage { paths, unstage })
            }
            "session.git.discard" => {
                if !flag("confirmed")? {
                    bail!("Confirm discarding these changes; nothing was changed");
                }
                decode_paths(&params["paths"])?.map(|paths| Self::Discard { paths })
            }
            _ => {
                let message = params["message"]
                    .as_str()
                    .context("missing message")?
                    .to_owned();
                if message.trim().is_empty() {
                    bail!("The commit message is empty");
                }
                if message.len() > MESSAGE_LIMIT || message.contains('\0') {
                    bail!(
                        "The commit message must be at most {} KiB with no NUL",
                        MESSAGE_LIMIT / 1024
                    );
                }
                Ok(Self::Commit {
                    message,
                    skip_hooks: flag("skip_hooks")?,
                })
            }
        };
        Ok((id, operation))
    }
}

/// One write handed to its worker.
pub struct Job {
    pub session: Session,
    pub common: PathBuf,
    pub operation: Operation,
    /// Set at shutdown: Git is asked to stop (SIGINT first, so it removes its lock
    /// files), then killed.
    pub cancel: Arc<AtomicBool>,
}

/// Runs a write to its reply: `result` `ok`, `refused` (nothing changed) or
/// `failed` (Git or a hook failed; see `reason` and `output`).
pub fn run(job: Job) -> Result<Value> {
    let workspace = PathBuf::from(&job.session.workspace);
    if !workspace.is_dir() {
        return Ok(refused(
            "workspace_unavailable",
            "The task's workspace no longer exists",
        ));
    }
    let reader = GitReader::until(
        &workspace,
        Instant::now() + Duration::from_secs(READ_SECONDS),
    )?;
    review::verify_identity(&reader, &job.common)
        .context("The workspace's repository changed; refresh the task")?;
    if let Some(lock) = index_lock(&reader)? {
        return Ok(index_locked(&lock));
    }
    let root = reader.root.clone();
    match job.operation {
        Operation::Stage { paths, unstage } => stage(&reader, &root, paths, unstage, &job.cancel),
        Operation::Discard { paths } => discard(&reader, &root, paths, &job.cancel),
        Operation::Commit {
            message,
            skip_hooks,
        } => commit(&reader, &root, &message, skip_hooks, &job.cancel),
    }
}

pub(crate) fn index_lock(reader: &GitReader) -> Result<Option<PathBuf>> {
    let index = reader.text(&["rev-parse", "--path-format=absolute", "--git-path", "index"])?;
    let lock = PathBuf::from(format!("{index}.lock"));
    Ok(lock.symlink_metadata().is_ok().then_some(lock))
}

pub(crate) fn index_locked(lock: &Path) -> Value {
    refused(
        "index_locked",
        format!(
            "Another Git process is using this workspace ({} exists). Wait for it to finish; if none is running, remove that file.",
            lock.display()
        ),
    )
}

/// Git's message when it couldn't take a lock another process holds.
fn lock_contention(output: &str) -> bool {
    output.contains(".lock': File exists")
}

/// Why a path's parents rule it out: every existing parent must be a real
/// folder (never a link). A missing parent is fine (a deleted folder's files);
/// the last component is never followed.
fn parent_problem(root: &Path, raw: &[u8]) -> Option<&'static str> {
    let parts: Vec<&[u8]> = raw.split(|b| *b == b'/').collect();
    let mut path = root.to_path_buf();
    for part in &parts[..parts.len() - 1] {
        path.push(OsStr::from_bytes(part));
        match path.symlink_metadata() {
            Ok(metadata) if metadata.is_dir() => {}
            Ok(metadata) if metadata.file_type().is_symlink() => return Some("parent_link"),
            Ok(_) => return Some("parent_not_folder"),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return None,
            Err(_) => return Some("unreadable"),
        }
    }
    None
}

/// `ls-files -s` records for `paths`, each as its path, a NUL, then its mode,
/// object and stage (one path can have several unmerged stages).
fn index_entries(reader: &GitReader, paths: &[Vec<u8>]) -> Result<BTreeSet<Vec<u8>>> {
    let mut args: Vec<&OsStr> = vec![
        OsStr::new("ls-files"),
        OsStr::new("-z"),
        OsStr::new("-s"),
        OsStr::new("--"),
    ];
    args.extend(paths.iter().map(|p| OsStr::from_bytes(p)));
    let mut entries = BTreeSet::new();
    reader.records(&args, None, 64 * 1024, READ_SECONDS, &mut |record| {
        if let Some(tab) = record.iter().position(|b| *b == b'\t') {
            let mut key = record[tab + 1..].to_vec();
            key.push(0);
            key.extend_from_slice(&record[..tab]);
            entries.insert(key);
        }
        true
    })?;
    Ok(entries)
}

/// The paths of `index_entries` records.
fn entry_paths(entries: &BTreeSet<Vec<u8>>) -> BTreeSet<Vec<u8>> {
    entries
        .iter()
        .filter_map(|key| key.split(|b| *b == 0).next().map(<[u8]>::to_vec))
        .collect()
}

/// Exact names on disk, per folder, for one request: a case-insensitive volume
/// (APFS) finds `README.md` when only `Readme.md` exists, a different file Git
/// would overwrite, remove or stage under the asked name.
#[derive(Default)]
struct Names(BTreeMap<PathBuf, Option<BTreeSet<Vec<u8>>>>);
impl Names {
    /// `case_conflict` when a part of `raw` that exists on disk is stored
    /// under another name (another letter case, or another Unicode
    /// normalization), `unreadable` when a folder can't be listed; None when
    /// every existing part matches byte for byte. A missing part ends the check.
    fn problem(&mut self, root: &Path, raw: &[u8]) -> Option<&'static str> {
        let mut folder = root.to_path_buf();
        for part in raw.split(|b| *b == b'/') {
            let path = folder.join(OsStr::from_bytes(part));
            if path.symlink_metadata().is_err() {
                return None;
            }
            let names = self.0.entry(folder.clone()).or_insert_with(|| {
                std::fs::read_dir(&folder).ok().map(|entries| {
                    entries
                        .filter_map(|entry| Some(entry.ok()?.file_name().as_bytes().to_vec()))
                        .collect()
                })
            });
            match names {
                None => return Some("unreadable"),
                Some(names) if !names.contains(part) => return Some("case_conflict"),
                Some(_) => {}
            }
            folder = path;
        }
        None
    }
}

fn stage(
    reader: &GitReader,
    root: &Path,
    paths: Vec<Vec<u8>>,
    unstage: bool,
    cancel: &AtomicBool,
) -> Result<Value> {
    let mut skipped = vec![];
    let mut kept = vec![];
    let mut names = Names::default();
    for raw in paths {
        // Unstaging only reads HEAD into the index; staging reads the disk.
        let problem = parent_problem(root, &raw)
            .or_else(|| (!unstage).then(|| names.problem(root, &raw)).flatten());
        match problem {
            Some(reason) => skipped.push(json!({"path":display(&raw),"reason":reason})),
            None => kept.push(raw),
        }
    }
    let before = index_entries(reader, &kept)?;
    if !unstage {
        // `git add` fails as a whole on a path that is neither on disk nor in
        // the index (gone since the list was read), and on an ignored one
        // named explicitly: leave those out so the rest still stage.
        let indexed = entry_paths(&before);
        let untracked = untracked_entries(reader, &kept)?;
        kept.retain(|raw| {
            let reason = if indexed.contains(raw) || has_child(&indexed, raw) {
                None
            } else if root
                .join(OsStr::from_bytes(raw))
                .symlink_metadata()
                .is_err()
            {
                Some("missing")
            } else if !untracked.contains(raw) && !has_child(&untracked, raw) {
                Some("ignored")
            } else {
                None
            };
            if let Some(reason) = reason {
                skipped.push(json!({"path":display(raw),"reason":reason}));
            }
            reason.is_none()
        });
    }
    if kept.is_empty() {
        return Ok(json!({"result":"ok","changed":0,"skipped":skipped}));
    }
    let mut command = user_git(root);
    command.arg("--literal-pathspecs");
    if unstage {
        // Also for a file only added (not in HEAD), and quiet about paths
        // that match nothing.
        command.args(["reset", "-q", "--"]);
    } else {
        command.args(["add", "-A", "--"]);
    }
    command.args(kept.iter().map(|p| OsStr::from_bytes(p)));
    let ran = execute(command, deadline(DEADLINE), cancel, STOP)?;
    if let Some(reply) = ran.problem() {
        return Ok(reply);
    }
    let after = index_entries(reader, &kept)?;
    let changed = entry_paths(&before.symmetric_difference(&after).cloned().collect());
    Ok(json!({"result":"ok","changed":changed.len(),"skipped":skipped}))
}

/// `ls-tree -r HEAD` entries for `paths`: path → mode.
fn head_entries(reader: &GitReader, paths: &[Vec<u8>]) -> Result<BTreeMap<Vec<u8>, Vec<u8>>> {
    let mut args: Vec<&OsStr> = ["ls-tree", "-z", "-r", "--full-tree", "HEAD", "--"]
        .into_iter()
        .map(OsStr::new)
        .collect();
    args.extend(paths.iter().map(|p| OsStr::from_bytes(p)));
    let mut entries = BTreeMap::new();
    reader.records(&args, None, 64 * 1024, READ_SECONDS, &mut |record| {
        if let Some(tab) = record.iter().position(|b| *b == b'\t') {
            let mode = record[..tab].split(|b| *b == b' ').next().unwrap_or(b"");
            entries.insert(record[tab + 1..].to_vec(), mode.to_vec());
        }
        true
    })?;
    Ok(entries)
}

fn untracked_entries(reader: &GitReader, paths: &[Vec<u8>]) -> Result<BTreeSet<Vec<u8>>> {
    let mut args: Vec<&OsStr> = ["ls-files", "-z", "--others", "--exclude-standard", "--"]
        .into_iter()
        .map(OsStr::new)
        .collect();
    args.extend(paths.iter().map(|p| OsStr::from_bytes(p)));
    let mut entries = BTreeSet::new();
    reader.records(&args, None, 64 * 1024, READ_SECONDS, &mut |record| {
        entries.insert(record.to_vec());
        true
    })?;
    Ok(entries)
}

fn has_child(keys: impl IntoIterator<Item = impl AsRef<[u8]>>, raw: &[u8]) -> bool {
    keys.into_iter().any(|key| {
        let key = key.as_ref();
        key.len() > raw.len() && key.starts_with(raw) && key[raw.len()] == b'/'
    })
}

/// What `discard` does with one path.
#[derive(Debug, PartialEq)]
enum Plan {
    /// In HEAD: restored from HEAD, index and working tree.
    Restore,
    /// Only in the index (added): unstaged, then its file removed.
    Unadd,
    /// Untracked and not ignored: its file removed.
    Remove,
    Keep(&'static str),
}

fn discard(
    reader: &GitReader,
    root: &Path,
    paths: Vec<Vec<u8>>,
    cancel: &AtomicBool,
) -> Result<Value> {
    let head = head_entries(reader, &paths)?;
    let index = entry_paths(&index_entries(reader, &paths)?);
    let untracked = untracked_entries(reader, &paths)?;
    let mut names = Names::default();
    let mut plans = Vec::new();
    for raw in paths {
        let on_disk = root.join(OsStr::from_bytes(&raw)).symlink_metadata().ok();
        let plan = if let Some(reason) = parent_problem(root, &raw) {
            Plan::Keep(reason)
        } else if let Some(reason) = names.problem(root, &raw) {
            // Another file differing only in letter case: Git would overwrite
            // or remove it under this name.
            Plan::Keep(reason)
        } else if head.get(&raw).is_some_and(|mode| mode == b"160000") {
            Plan::Keep("submodule")
        } else if has_child(head.keys(), &raw)
            || has_child(&index, &raw)
            // A folder where a file was: restoring would delete what it holds.
            || on_disk.as_ref().is_some_and(|m| m.is_dir())
        {
            Plan::Keep("folder")
        } else if head.contains_key(&raw) {
            Plan::Restore
        } else if index.contains(&raw) {
            Plan::Unadd
        } else if on_disk.is_none() {
            Plan::Keep("missing")
        } else if untracked.contains(&raw) {
            Plan::Remove
        } else {
            // Ignored, or inside a submodule or nested repository.
            Plan::Keep("not_changed")
        };
        plans.push((raw, plan));
    }
    let group = |plan: Plan| -> Vec<Vec<u8>> {
        plans
            .iter()
            .filter(|(_, p)| *p == plan)
            .map(|(raw, _)| raw.clone())
            .collect()
    };
    let restore = group(Plan::Restore);
    let unadd = group(Plan::Unadd);
    let mut remove = group(Plan::Remove);
    let mut restored = vec![];
    let mut removed = vec![];
    let mut kept: Vec<Value> = plans
        .iter()
        .filter_map(|(raw, plan)| match plan {
            Plan::Keep(reason) => Some(json!({"path":display(raw),"reason":reason})),
            _ => None,
        })
        .collect();
    let keep = |kept: &mut Vec<Value>, paths: &[Vec<u8>], reason: &str| {
        kept.extend(
            paths
                .iter()
                .map(|raw| json!({"path":display(raw),"reason":reason})),
        )
    };
    let mut output = String::new();
    let mut output_truncated = false;
    // Why the last step failed, when it did; a timeout, cancellation or
    // another process's lock also stops the steps after it.
    let mut stopped: Option<&'static str> = None;
    let mut write = |args: &[&str], paths: &[Vec<u8>]| -> Result<Option<&'static str>> {
        if paths.is_empty() {
            return Ok(None);
        }
        let mut command = user_git(root);
        command.arg("--literal-pathspecs").args(args).arg("--");
        command.args(paths.iter().map(|p| OsStr::from_bytes(p)));
        let ran = execute(command, deadline(DEADLINE), cancel, STOP)?;
        if ran.success() {
            return Ok(None);
        }
        output.push_str(&ran.output);
        output_truncated |= ran.truncated;
        Ok(Some(if ran.timed_out {
            "timeout"
        } else if ran.cancelled {
            "cancelled"
        } else if lock_contention(&ran.output) {
            "index_locked"
        } else {
            "git_failed"
        }))
    };
    match write(
        &["restore", "--source=HEAD", "--staged", "--worktree"],
        &restore,
    )? {
        None => restored.extend(restore.iter().map(|raw| json!(display(raw)))),
        Some(reason) => {
            keep(&mut kept, &restore, reason);
            if reason != "git_failed" {
                stopped = Some(reason);
            }
        }
    }
    match stopped {
        Some(reason) => keep(&mut kept, &unadd, reason),
        None => match write(&["reset", "-q"], &unadd)? {
            None => remove.extend(unadd),
            Some(reason) => {
                keep(&mut kept, &unadd, reason);
                if reason != "git_failed" {
                    stopped = Some(reason);
                }
            }
        },
    }
    if let Some(reason) = stopped.filter(|r| *r == "cancelled") {
        keep(&mut kept, &remove, reason);
        remove.clear();
    }
    for raw in remove {
        match remove_entry(root, &raw) {
            Ok(()) => removed.push(json!(display(&raw))),
            // Unstaged and already gone from disk: no longer a change.
            Err("missing") if index.contains(&raw) => removed.push(json!(display(&raw))),
            Err(reason) => kept.push(json!({"path":display(&raw),"reason":reason})),
        }
    }
    let mut reply = json!({"result":"ok","restored":restored,"removed":removed,"kept":kept});
    if !output.is_empty() {
        reply["output"] = json!(output);
        reply["output_truncated"] = json!(output_truncated);
    }
    Ok(reply)
}

/// Removes the entry at raw `relative` under `root` when it is a regular file
/// or a link (the link itself, never what it points to). Each parent is
/// opened with `O_NOFOLLOW | O_DIRECTORY` from `root`, so nothing outside the
/// workspace can be reached even if a folder is swapped for a link meanwhile.
/// Folders and special files are kept.
fn remove_entry(root: &Path, raw: &[u8]) -> std::result::Result<(), &'static str> {
    struct Fd(i32);
    impl Drop for Fd {
        fn drop(&mut self) {
            unsafe { libc::close(self.0) };
        }
    }
    let open = |at: Option<&Fd>, name: &CString| -> std::result::Result<Fd, &'static str> {
        let flags = libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
        let fd = unsafe {
            match at {
                Some(dir) => libc::openat(dir.0, name.as_ptr(), flags),
                None => libc::open(name.as_ptr(), flags),
            }
        };
        if fd >= 0 {
            return Ok(Fd(fd));
        }
        Err(match std::io::Error::last_os_error().raw_os_error() {
            Some(libc::ENOENT) => "missing",
            // macOS reports a link opened with O_DIRECTORY as ENOTDIR: look.
            Some(libc::ELOOP | libc::ENOTDIR) => {
                let mut stat: libc::stat = unsafe { std::mem::zeroed() };
                let at = at.map_or(libc::AT_FDCWD, |dir| dir.0);
                let linked = unsafe {
                    libc::fstatat(at, name.as_ptr(), &mut stat, libc::AT_SYMLINK_NOFOLLOW)
                } == 0
                    && stat.st_mode & libc::S_IFMT == libc::S_IFLNK;
                if linked {
                    "parent_link"
                } else {
                    "parent_not_folder"
                }
            }
            _ => "unreadable",
        })
    };
    let cstring = |bytes: &[u8]| CString::new(bytes.to_vec()).map_err(|_| "path_invalid");
    let mut dir = open(None, &cstring(root.as_os_str().as_bytes())?)?;
    let parts: Vec<&[u8]> = raw.split(|b| *b == b'/').collect();
    let (last, parents) = parts.split_last().ok_or("path_invalid")?;
    for part in parents {
        dir = open(Some(&dir), &cstring(part)?)?;
    }
    let name = cstring(last)?;
    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
    if unsafe { libc::fstatat(dir.0, name.as_ptr(), &mut stat, libc::AT_SYMLINK_NOFOLLOW) } != 0 {
        return Err(
            if std::io::Error::last_os_error().raw_os_error() == Some(libc::ENOENT) {
                "missing"
            } else {
                "unreadable"
            },
        );
    }
    match stat.st_mode & libc::S_IFMT {
        libc::S_IFREG | libc::S_IFLNK => {}
        libc::S_IFDIR => return Err("folder"),
        _ => return Err("not_a_file"),
    }
    // Without AT_REMOVEDIR, unlinkat refuses a folder that replaced the file.
    if unsafe { libc::unlinkat(dir.0, name.as_ptr(), 0) } != 0 {
        return Err("unremovable");
    }
    Ok(())
}

/// Why Git doesn't know who the user is; None when it does. Git can make up
/// an identity from the account and host name, which then lands in history,
/// so a name and an email must be configured (`user.*`, or `author.*` and
/// `committer.*`) or set in the environment.
fn identity_problem(root: &Path, cancel: &AtomicBool) -> Result<Option<String>> {
    let missing = "Git doesn't know who you are, so it can't commit. Set your name and email in Terminal: git config --global user.name \"Your Name\" and git config --global user.email \"you@example.com\"";
    let read = Duration::from_secs(READ_SECONDS);
    for variable in ["GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"] {
        let mut command = user_git(root);
        command.args(["var", variable]);
        let ran = execute(command, read, cancel, STOP)?;
        if !ran.success() {
            return Ok(Some(format!("{missing}. Git said: {}", ran.output.trim())));
        }
    }
    let configured = |key: &str| -> Result<bool> {
        let mut command = user_git(root);
        command.args(["config", "--get", key]);
        let ran = execute(command, read, cancel, STOP)?;
        Ok(ran.success() && !ran.output.trim().is_empty())
    };
    let set = |role: &str, field: &str, variable: &str| -> Result<bool> {
        Ok(configured(&format!("{role}.{field}"))?
            || user_variable(variable).is_some()
            || (field == "email" && user_variable("EMAIL").is_some()))
    };
    let name = configured("user.name")?
        || (set("author", "name", "GIT_AUTHOR_NAME")?
            && set("committer", "name", "GIT_COMMITTER_NAME")?);
    let email = configured("user.email")?
        || (set("author", "email", "GIT_AUTHOR_EMAIL")?
            && set("committer", "email", "GIT_COMMITTER_EMAIL")?);
    Ok((!name || !email).then(|| missing.to_owned()))
}

/// Whether a hook that can refuse a commit is installed (in `core.hooksPath`
/// or the repository's hooks folder) and executable. Asked of the user's Git:
/// the review's reader turns hooks off.
fn refusing_hook(root: &Path, cancel: &AtomicBool) -> Result<bool> {
    use std::os::unix::fs::PermissionsExt;
    for name in ["pre-commit", "prepare-commit-msg", "commit-msg"] {
        let mut command = user_git(root);
        command.args([
            "rev-parse",
            "--path-format=absolute",
            "--git-path",
            &format!("hooks/{name}"),
        ]);
        let ran = execute(command, Duration::from_secs(READ_SECONDS), cancel, STOP)?;
        if !ran.success() {
            // Unknown: don't blame or clear a hook.
            return Ok(true);
        }
        let path = ran.output.trim_end_matches('\n');
        if std::fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
        {
            return Ok(true);
        }
    }
    Ok(false)
}

fn commit(
    reader: &GitReader,
    root: &Path,
    message: &str,
    skip_hooks: bool,
    cancel: &AtomicBool,
) -> Result<Value> {
    let mut unmerged = false;
    reader.records(
        &["ls-files", "-z", "-u"],
        None,
        64 * 1024,
        READ_SECONDS,
        &mut |_| {
            unmerged = true;
            false
        },
    )?;
    if unmerged {
        return Ok(refused(
            "unmerged",
            "This workspace has unresolved merge conflicts; resolve them (or ask the agent to) before committing",
        ));
    }
    let (staged, _, _) = reader.status_bytes(
        &[
            "diff",
            "--cached",
            "--quiet",
            "--no-ext-diff",
            "--ignore-submodules=none",
        ],
        0,
    )?;
    if !staged {
        return Ok(refused(
            "nothing_staged",
            "Nothing is staged; stage the files to commit first",
        ));
    }
    if let Some(detail) = identity_problem(root, cancel)? {
        return Ok(refused("identity_missing", detail));
    }
    let before = reader.text(&["rev-parse", "HEAD"])?;
    let mut command = user_git(root);
    command.args(["commit", "-m", message.trim()]);
    if skip_hooks {
        command.arg("--no-verify");
    }
    let limit = deadline(COMMIT_DEADLINE);
    let ran = execute(command, limit, cancel, STOP)?;
    // Whatever Git's exit, the commit exists once HEAD moved onto a child of
    // the previous HEAD: a post-commit hook can overrun or fail after it.
    let after = GitReader::until(root, Instant::now() + Duration::from_secs(READ_SECONDS))?;
    let head = after.text(&["rev-parse", "HEAD"])?;
    let committed = head != before
        && after
            .text(&["rev-parse", &format!("{head}^")])
            .is_ok_and(|parent| parent == before);
    if !committed {
        let stopped = format!("nothing was committed. {SET_ASIDE}");
        if ran.timed_out {
            return Ok(failed(
                "hook_timeout",
                format!(
                    "The commit didn't finish within {} seconds and was stopped (a hook may be waiting for input); {stopped}",
                    limit.as_secs()
                ),
                &ran,
            ));
        }
        if ran.cancelled {
            return Ok(failed(
                "cancelled",
                format!("Noon shut down during the commit; {stopped}"),
                &ran,
            ));
        }
        if lock_contention(&ran.output) {
            return Ok(refused(
                "index_locked",
                "Another Git process is using this workspace; try again when it finishes",
            ));
        }
        let (reason, detail) = if head != before {
            ("commit_failed", "HEAD moved, but not to a new commit on the previous one; check the workspace's history")
        } else if ran.output.contains("failed to sign") {
            (
                "signing_failed",
                "Git couldn't sign the commit; see its output",
            )
        } else if !skip_hooks && refusing_hook(root, cancel)? {
            ("hook_failed", "A hook refused the commit; see its output")
        } else {
            ("commit_failed", "Git didn't commit; see its output")
        };
        return Ok(failed(reason, detail, &ran));
    }
    let files = after.bytes(&[
        "diff-tree",
        "-r",
        "-z",
        "--no-commit-id",
        "--name-only",
        "--root",
        &head,
    ])?;
    let files_changed = files.split(|b| *b == 0).filter(|p| !p.is_empty()).count();
    let summary = message
        .trim()
        .lines()
        .next()
        .unwrap_or_default()
        .trim()
        .to_owned();
    let mut reply = json!({"result":"ok","commit":head,"summary":summary,
        "files_changed":files_changed,"output":ran.output,"output_truncated":ran.truncated});
    // Committed, then a hook after the commit (post-commit) overran, was
    // stopped at shutdown or failed.
    let warning = if ran.timed_out {
        Some((
            "hook_timeout",
            format!("Committed, but a hook that runs after the commit didn't finish within {} seconds and was stopped", limit.as_secs()),
        ))
    } else if ran.cancelled {
        Some((
            "cancelled",
            "Committed; Noon shut down while a hook that runs after the commit was still running"
                .to_owned(),
        ))
    } else if !ran.success() {
        Some((
            "exit_status",
            "Committed, but Git reported an error afterwards; see its output".to_owned(),
        ))
    } else {
        None
    };
    if let Some((reason, detail)) = warning {
        reply["warning"] = json!(reason);
        reply["detail"] = json!(detail);
    }
    Ok(reply)
}

pub(crate) struct Ran {
    pub(crate) status: Option<ExitStatus>,
    pub(crate) timed_out: bool,
    pub(crate) cancelled: bool,
    pub(crate) output: String,
    pub(crate) truncated: bool,
}
impl Ran {
    pub(crate) fn success(&self) -> bool {
        !self.timed_out && !self.cancelled && self.status.is_some_and(|s| s.success())
    }
    /// The reply for a failed stage, or None when it succeeded.
    fn problem(&self) -> Option<Value> {
        if self.timed_out {
            return Some(failed(
                "timeout",
                "Git didn't finish in time and was stopped",
                self,
            ));
        }
        if self.cancelled {
            return Some(failed(
                "cancelled",
                "Noon shut down during the change",
                self,
            ));
        }
        if self.success() {
            return None;
        }
        if lock_contention(&self.output) {
            return Some(refused(
                "index_locked",
                "Another Git process is using this workspace; try again when it finishes",
            ));
        }
        Some(failed("git_failed", "Git refused the change", self))
    }
}

/// The last `OUTPUT_LIMIT` bytes of combined output.
#[derive(Default)]
pub(crate) struct Tail {
    bytes: VecDeque<u8>,
    total: usize,
}
impl Tail {
    /// The kept output as text, and whether earlier output was dropped.
    pub(crate) fn text(&self) -> (String, bool) {
        let bytes: Vec<u8> = self.bytes.iter().copied().collect();
        (
            String::from_utf8_lossy(&bytes).into_owned(),
            self.total > OUTPUT_LIMIT,
        )
    }
    /// Adds a line of Noon's own (a step's heading) to the output.
    pub(crate) fn note(&mut self, line: &str) {
        self.push(line.as_bytes());
    }
    fn push(&mut self, bytes: &[u8]) {
        self.total += bytes.len();
        self.bytes.extend(bytes);
        let excess = self.bytes.len().saturating_sub(OUTPUT_LIMIT);
        self.bytes.drain(..excess);
    }
}

/// Runs `command` (in a process group of its own) with combined, bounded
/// output. At the deadline, or when `cancel` is set, its group is stopped as
/// `stop` says: SIGINT, then SIGTERM and SIGKILL only while anything of the
/// group is still running, so a hook that cleans up on Ctrl-C can finish.
pub(crate) fn execute(
    command: Command,
    deadline: Duration,
    cancel: &AtomicBool,
    stop: Stop,
) -> Result<Ran> {
    execute_into(
        command,
        deadline,
        cancel,
        stop,
        Arc::new(Mutex::new(Tail::default())),
        None,
    )
}

/// `execute`, adding the output to `tail` as it arrives (GP3: a running
/// repository operation's output is read while it runs). The reply's output is
/// all of `tail`'s.
pub(crate) fn execute_into(
    mut command: Command,
    deadline: Duration,
    cancel: &AtomicBool,
    stop: Stop,
    tail: Arc<Mutex<Tail>>,
    log: Option<&Path>,
) -> Result<Ran> {
    let sink = Arc::clone(&tail);
    // Set once the command's group has ended: a log file has no end of its own.
    let ended = Arc::new(AtomicBool::new(false));
    let reading = match log {
        None => {
            let (mut reader, writer) = std::io::pipe()?;
            command.stdout(writer.try_clone()?).stderr(writer);
            std::thread::spawn(move || {
                let mut buffer = [0u8; 8192];
                while let Ok(n) = reader.read(&mut buffer) {
                    if n == 0 {
                        break;
                    }
                    sink.lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .push(&buffer[..n]);
                }
            })
        }
        Some(path) => {
            // GP3: output that outlives the runtime. A pipe's reader goes away
            // when the runtime exits and Git, still writing, would die of
            // SIGPIPE halfway through updating the checkout's files.
            use std::os::unix::fs::OpenOptionsExt;
            let file = std::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .mode(0o600)
                .open(path)
                .with_context(|| format!("could not open {}", path.display()))?;
            let mut reader = std::fs::File::open(path)?;
            std::io::Seek::seek(&mut reader, std::io::SeekFrom::End(0))?;
            command.stdout(file.try_clone()?).stderr(file);
            let ended = Arc::clone(&ended);
            std::thread::spawn(move || {
                let mut buffer = [0u8; 8192];
                loop {
                    let finished = ended.load(Ordering::SeqCst);
                    match reader.read(&mut buffer) {
                        Ok(0) | Err(_) if finished => break,
                        Ok(0) | Err(_) => std::thread::sleep(Duration::from_millis(50)),
                        Ok(n) => sink
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .push(&buffer[..n]),
                    }
                }
            })
        }
    };
    let spawned = command.spawn();
    drop(command);
    let mut child = match spawned {
        Ok(child) => child,
        Err(error) => {
            ended.store(true, Ordering::SeqCst);
            return Err(anyhow::Error::from(error).context("could not start /usr/bin/git"));
        }
    };
    let group = -(child.id() as i32);
    let end = Instant::now() + deadline;
    // The last signal sent to the group and when.
    let mut signalled: Option<(i32, Instant)> = None;
    let mut timed_out = false;
    let mut cancelled = false;
    let mut status = None;
    loop {
        if status.is_none() {
            match child.try_wait() {
                Ok(found) => status = found,
                Err(error) => {
                    unsafe { libc::kill(group, libc::SIGKILL) };
                    let _ = child.wait();
                    ended.store(true, Ordering::SeqCst);
                    return Err(error.into());
                }
            }
        }
        let now = Instant::now();
        match signalled {
            None if status.is_some() => break,
            None if now >= end || cancel.load(Ordering::SeqCst) => {
                timed_out = now >= end;
                cancelled = !timed_out;
                unsafe { libc::kill(group, libc::SIGINT) };
                signalled = Some((libc::SIGINT, now));
            }
            None => {}
            Some((signal, at)) => {
                // Git is reaped; the group lives while any hook process does.
                let running = status.is_none() || unsafe { libc::kill(group, 0) } == 0;
                if !running {
                    break;
                }
                if signal == libc::SIGINT && now >= at + stop.interrupt {
                    unsafe { libc::kill(group, libc::SIGTERM) };
                    signalled = Some((libc::SIGTERM, now));
                } else if signal == libc::SIGTERM && now >= at + stop.terminate {
                    unsafe { libc::kill(group, libc::SIGKILL) };
                    if status.is_none() {
                        status = child.wait().ok();
                    }
                    break;
                }
            }
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    ended.store(true, Ordering::SeqCst);
    let grace = Instant::now() + OUTPUT_GRACE;
    while !reading.is_finished() && Instant::now() < grace {
        std::thread::sleep(Duration::from_millis(10));
    }
    let (output, truncated) = tail.lock().unwrap_or_else(|e| e.into_inner()).text();
    Ok(Ran {
        status,
        timed_out,
        cancelled,
        output,
        truncated,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{engine::general_purpose::STANDARD, Engine};
    use std::os::unix::fs::symlink;

    fn id(path: &str) -> Value {
        json!(STANDARD.encode(path.as_bytes()))
    }

    #[test]
    fn requests_are_checked_before_any_work() {
        let (session, operation) = Operation::parse(
            "session.git.stage",
            &json!({"id":"s","paths":[id("a.txt"), json!(format!("untracked:{}", STANDARD.encode("b"))), id("a.txt")]}),
        )
        .unwrap();
        assert_eq!(session, "s");
        match operation.unwrap() {
            Operation::Stage { paths, unstage } => {
                assert_eq!(paths, vec![b"a.txt".to_vec(), b"b".to_vec()]);
                assert!(!unstage);
            }
            other => panic!("{other:?}"),
        }
        for bad in ["../x", "/etc/passwd", ".git/config", "a/.GIT/x", "a//b"] {
            let (_, operation) =
                Operation::parse("session.git.stage", &json!({"id":"s","paths":[id(bad)]}))
                    .unwrap();
            let refusal = operation.unwrap_err();
            assert_eq!(refusal["reason"], "path_invalid", "{bad}");
            assert_eq!(refusal["result"], "refused");
        }
        let (_, operation) = Operation::parse(
            "session.git.stage",
            &json!({"id":"s","paths":["not base64!"]}),
        )
        .unwrap();
        assert_eq!(operation.unwrap_err()["reason"], "path_invalid");
        let too_many: Vec<Value> = (0..=PATHS_LIMIT).map(|i| id(&format!("f{i}"))).collect();
        assert!(
            Operation::parse("session.git.stage", &json!({"id":"s","paths":too_many})).is_err()
        );
        assert!(Operation::parse("session.git.stage", &json!({"id":"s","paths":[]})).is_err());
        assert!(Operation::parse(
            "session.git.stage",
            &json!({"id":"s","paths":[id("a")],"extra":1})
        )
        .is_err());
        // Discard needs explicit confirmation.
        assert!(
            Operation::parse("session.git.discard", &json!({"id":"s","paths":[id("a")]})).is_err()
        );
        assert!(Operation::parse(
            "session.git.discard",
            &json!({"id":"s","paths":[id("a")],"confirmed":false})
        )
        .is_err());
        assert!(Operation::parse(
            "session.git.discard",
            &json!({"id":"s","paths":[id("a")],"confirmed":true})
        )
        .unwrap()
        .1
        .is_ok());
        // Commit messages: non-blank, bounded, no NUL.
        for bad in ["", "  \n\t", "a\0b"] {
            assert!(
                Operation::parse("session.git.commit", &json!({"id":"s","message":bad})).is_err(),
                "{bad:?}"
            );
        }
        let long = "x".repeat(MESSAGE_LIMIT + 1);
        assert!(Operation::parse("session.git.commit", &json!({"id":"s","message":long})).is_err());
        match Operation::parse(
            "session.git.commit",
            &json!({"id":"s","message":"Fix it\n\nBody","skip_hooks":true}),
        )
        .unwrap()
        .1
        .unwrap()
        {
            Operation::Commit {
                message,
                skip_hooks,
            } => assert!(message.starts_with("Fix it") && skip_hooks),
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn parents_must_be_real_folders_but_may_be_missing() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let outside = tempfile::tempdir().unwrap();
        std::fs::create_dir(root.join("real")).unwrap();
        std::fs::write(root.join("file"), "x").unwrap();
        symlink(outside.path(), root.join("linked")).unwrap();
        assert_eq!(parent_problem(&root, b"real/a"), None);
        assert_eq!(parent_problem(&root, b"gone/deeper/a"), None);
        assert_eq!(parent_problem(&root, b"top"), None);
        assert_eq!(parent_problem(&root, b"linked/a"), Some("parent_link"));
        assert_eq!(parent_problem(&root, b"file/a"), Some("parent_not_folder"));
        // The last component is never followed.
        assert_eq!(parent_problem(&root, b"linked"), None);
    }

    #[test]
    fn removal_takes_files_and_links_never_folders_or_link_targets() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let secret = outside.path().join("secret");
        std::fs::write(&secret, "keep").unwrap();
        std::fs::create_dir_all(root.join("sub/folder")).unwrap();
        std::fs::write(root.join("sub/file"), "x").unwrap();
        symlink(&secret, root.join("leaf")).unwrap();
        symlink(outside.path(), root.join("linked")).unwrap();
        unsafe {
            let fifo = CString::new(root.join("fifo").as_os_str().as_bytes()).unwrap();
            assert_eq!(libc::mkfifo(fifo.as_ptr(), 0o600), 0);
        }
        assert_eq!(remove_entry(&root, b"sub/file"), Ok(()));
        assert!(!root.join("sub/file").exists());
        assert_eq!(remove_entry(&root, b"leaf"), Ok(()));
        assert!(root.join("leaf").symlink_metadata().is_err());
        assert_eq!(std::fs::read_to_string(&secret).unwrap(), "keep");
        assert_eq!(remove_entry(&root, b"linked/secret"), Err("parent_link"));
        assert!(secret.exists());
        assert_eq!(remove_entry(&root, b"sub/folder"), Err("folder"));
        assert_eq!(remove_entry(&root, b"fifo"), Err("not_a_file"));
        assert_eq!(remove_entry(&root, b"sub/gone"), Err("missing"));
        assert_eq!(remove_entry(&root, b"gone/x"), Err("missing"));
    }

    const QUICK: Stop = Stop {
        interrupt: Duration::from_millis(400),
        terminate: Duration::from_millis(400),
    };

    fn shell(script: &str) -> Command {
        use std::os::unix::process::CommandExt;
        let mut command = Command::new("/bin/sh");
        command
            .arg("-c")
            .arg(script)
            .stdin(std::process::Stdio::null())
            .process_group(0);
        command
    }

    #[test]
    fn a_timed_out_command_is_stopped_with_its_group() {
        let dir = tempfile::tempdir().unwrap();
        let marker = dir.path().join("survived");
        // A background job of a script ignores SIGINT: SIGTERM ends it.
        let script = format!(
            "echo started; (sleep 3; touch '{}') & sleep 30",
            marker.display()
        );
        let started = Instant::now();
        let ran = execute(
            shell(&script),
            Duration::from_millis(300),
            &AtomicBool::new(false),
            QUICK,
        )
        .unwrap();
        assert!(ran.timed_out && !ran.success());
        assert!(ran.output.contains("started"));
        assert!(started.elapsed() < Duration::from_secs(3));
        std::thread::sleep(Duration::from_millis(3500));
        assert!(
            !marker.exists(),
            "the background child was stopped with the group"
        );
        let ran = execute(
            shell("sleep 30"),
            Duration::from_secs(30),
            &AtomicBool::new(true),
            QUICK,
        )
        .unwrap();
        assert!(ran.cancelled && !ran.timed_out && !ran.success());
    }

    #[test]
    fn stopping_escalates_from_interrupt_to_terminate_to_kill() {
        let dir = tempfile::tempdir().unwrap();
        let log = dir.path().join("signals");
        // Ignores both: only SIGKILL ends it, after both graces.
        let script = format!(
            "trap 'echo INT >> \"{0}\"' INT; trap 'echo TERM >> \"{0}\"' TERM; echo ready; while :; do sleep 0.05; done",
            log.display()
        );
        let started = Instant::now();
        let ran = execute(
            shell(&script),
            Duration::from_millis(300),
            &AtomicBool::new(false),
            QUICK,
        )
        .unwrap();
        assert!(ran.timed_out);
        assert!(started.elapsed() >= Duration::from_millis(300 + 400 + 400));
        assert_eq!(std::fs::read_to_string(&log).unwrap(), "INT\nTERM\n");
        // A hook that cleans up on Ctrl-C (as pre-commit and lint-staged do)
        // finishes it, and nothing more is sent.
        let restored = dir.path().join("restored");
        let script = format!(
            "trap 'sleep 0.2; echo restored > \"{}\"; exit 130' INT; trap 'echo TERM >> \"{}\"' TERM; while :; do sleep 0.05; done",
            restored.display(),
            log.display()
        );
        let started = Instant::now();
        let ran = execute(
            shell(&script),
            Duration::from_millis(300),
            &AtomicBool::new(false),
            Stop {
                interrupt: Duration::from_secs(5),
                terminate: Duration::from_secs(5),
            },
        )
        .unwrap();
        assert!(ran.timed_out);
        assert_eq!(std::fs::read_to_string(&restored).unwrap(), "restored\n");
        assert_eq!(
            std::fs::read_to_string(&log).unwrap(),
            "INT\nTERM\n",
            "no SIGTERM"
        );
        assert!(started.elapsed() < Duration::from_secs(4));
    }

    #[test]
    fn output_keeps_its_last_64_kib() {
        let ran = execute(
            shell("head -c 100000 /dev/zero | tr '\\0' a; printf END"),
            Duration::from_secs(10),
            &AtomicBool::new(false),
            QUICK,
        )
        .unwrap();
        assert!(ran.success() && ran.truncated);
        assert_eq!(ran.output.len(), OUTPUT_LIMIT);
        assert!(ran.output.ends_with("END"));
    }

    #[test]
    fn redirecting_variables_never_reach_git() {
        let command = user_git(Path::new("/tmp"));
        let envs: BTreeMap<_, _> = command
            .get_envs()
            .map(|(k, v)| (k.to_os_string(), v.map(|v| v.to_os_string())))
            .collect();
        assert_eq!(
            envs.get(OsStr::new("GIT_TERMINAL_PROMPT")),
            Some(&Some("0".into()))
        );
        assert_eq!(
            envs.get(OsStr::new("GIT_EDITOR")),
            Some(&Some("true".into()))
        );
        for name in REDIRECTING {
            assert!(
                !matches!(envs.get(OsStr::new(name)), Some(Some(_))),
                "{name} reaches Git"
            );
        }
        assert_eq!(user_variable("GIT_DIR"), None);
    }
}
