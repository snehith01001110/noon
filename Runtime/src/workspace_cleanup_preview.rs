//! Workspace Cleanup's look at one workspace: how it stands (`workspace_loss`, the
//! judgement that deletes it) in the words the app reads, with its size and the
//! ignored files that go with it. Reads only. Also what that judgement knows of
//! tools' litter, Git LFS and unfinished Git operations.
use crate::{
    database::Session,
    integration,
    repository_identity::Repository,
    review::GitReader,
    workspace_cleanup_files::{self as files, Usage},
    workspace_loss::{self as loss, Kept, Made},
};
use anyhow::{bail, Result};
use rusqlite::{Connection, OptionalExtension};
use serde_json::{json, Value};
use std::{
    collections::BTreeSet,
    fs,
    os::unix::{ffi::OsStrExt, fs::OpenOptionsExt},
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

/// Listed disposable entries, at most; the rest are counted.
const DISPOSABLE_LISTED: usize = 64;
/// Files that tools write into every checkout, never work: Finder's folder
/// settings anywhere, and Claude Code's per-checkout permission choices.
pub(crate) fn litter(path: &Path) -> bool {
    path.file_name() == Some(std::ffi::OsStr::new(".DS_Store"))
        || path == Path::new(".claude/settings.local.json")
}

/// Whether the repository's LFS storage holds the pointer's content, checked as
/// strictly as the file: it is what remains.
fn lfs_stored(common: &Path, pointer: &crate::lfs::Pointer, deadline: Instant) -> Result<bool> {
    let hex: String = pointer.oid.iter().map(|b| format!("{b:02x}")).collect();
    let stored = common
        .join("lfs/objects")
        .join(&hex[0..2])
        .join(&hex[2..4])
        .join(&hex);
    match fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(&stored)
    {
        Ok(mut copy) if copy.metadata()?.is_file() => {
            crate::lfs::matches(&mut copy, (stored, Vec::new()), pointer, deadline)
        }
        _ => Ok(false),
    }
}
/// NL1: the files Git calls changed only because Git LFS put the content in
/// place of its pointer (filters are off here), with that content stored in the
/// repository: nothing is lost with them. A changed mode is a change. `named`
/// is the workspace's own path, wherever its files are now; `env` may name another
/// index.
pub(crate) fn lfs_unchanged(
    workspace: &GitReader,
    common: &Path,
    checkout: &Path,
    named: &Path,
    env: &[(&str, &std::ffi::OsStr)],
    deadline: Instant,
) -> Result<BTreeSet<Vec<u8>>> {
    let args = ["diff-files", "--raw", "--no-abbrev", "-z"];
    let (_, raw, truncated) = workspace.run_with(&args, 64 * 1024 * 1024, None, env)?;
    if truncated {
        bail!("Too many changed files to list");
    }
    let mut fields = raw.split(|b| *b == 0);
    let mut changed = Vec::new();
    while let (Some(about), Some(path)) = (fields.next(), fields.next()) {
        // ":<index mode> <file mode> <index object> <file object> M"
        let about = std::str::from_utf8(about)?;
        let about: Vec<&str> = about.trim_start_matches(':').split(' ').collect();
        if let [before, after, oid, _, "M"] = about[..] {
            if before == after && before.starts_with("100") {
                changed.push((path.to_vec(), oid.to_owned()));
            }
        }
    }
    let pointers =
        workspace.lfs_pointer_blobs(changed.iter().map(|(_, oid)| oid.clone()).collect())?;
    let mut same = BTreeSet::new();
    for (path, oid) in changed {
        let Some(pointer) = pointers.get(&oid) else {
            continue;
        };
        let mut file = fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(checkout.join(<std::ffi::OsStr as OsStrExt>::from_bytes(&path)))?;
        let key = (named.to_owned(), path.clone());
        if file.metadata()?.is_file()
            && crate::lfs::matches(&mut file, key, pointer, deadline)?
            && lfs_stored(common, pointer, deadline)?
        {
            same.insert(path);
        }
    }
    Ok(same)
}
/// Why Noon's own worktrees are locked (`git worktree lock`'s reason).
pub(crate) const RETAINED: &[u8] = b"Atlas workspace: retain until explicitly reviewed\n";

/// Work that neither `git status` nor a branch shows, in a worktree's record: a Git
/// operation under way (it may hold an autostash), or submodules, whose repositories
/// are kept there and go with it. In a sentence's end.
pub(crate) fn unfinished(record: &Path) -> Option<&'static str> {
    let there = |name: &str| fs::symlink_metadata(record.join(name)).is_ok();
    if there("modules") {
        return Some("submodules were set up in it");
    }
    [
        "MERGE_HEAD",
        "MERGE_AUTOSTASH",
        "CHERRY_PICK_HEAD",
        "REVERT_HEAD",
        "rebase-apply",
        "rebase-merge",
        "sequencer",
        "BISECT_LOG",
        "index.lock",
        "HEAD.lock",
    ]
    .into_iter()
    .any(there)
    .then_some("a Git operation in it isn't finished")
}

/// What to look at, read on the control loop.
pub struct Asked {
    pub session: Session,
    pub repository: Repository,
    pub made: Made,
    /// The branch to check against; without it the one the task was merged into, else
    /// the project's checked-out branch, else main or master.
    pub target: Option<String>,
    pub merged_into: Option<String>,
    /// Why nothing is to be looked at: it is being deleted already.
    pub pending: Option<String>,
}

pub fn preview(asked: Asked, data: &Path) -> Result<Value> {
    let session = &asked.session;
    let mut report = json!({"version":1,"session_id":session.id,"workspace":session.workspace,
        "branch":session.branch,"base_commit":session.base_commit,"target_ref":asked.target,
        "target_source":if asked.target.is_some() {"requested"} else {"unresolved"},
        "workspace_head":null,"target_commit":null,"kind":"unavailable","eligible":false,
        "reason":"evidence_unavailable","message":"","workspace_bytes":null,
        "disposable":[],"disposable_omitted":0,"disposable_bytes":0,
        "mutation_performed":false,"cleanup_authorized":false,"observed_at":crate::protocol::now()});
    match look(&asked, data, &mut report) {
        Ok(None) => {
            report["kind"] = json!("ready");
            report["eligible"] = json!(true);
            report["reason"] = json!("clean_integrated_owned");
            report["message"] = json!("Its work is merged; nothing else is in it.");
        }
        Ok(Some(kept)) => {
            report["kind"] = json!("refused");
            report["reason"] = json!(kept.code);
            report["message"] = json!(kept.why.chars().take(2048).collect::<String>());
        }
        Err(error) => {
            report["message"] = json!(format!("{error:#}").chars().take(2048).collect::<String>());
        }
    }
    // For the user to read; what can't be measured in a moment has no size.
    report["workspace_bytes"] = json!(loss::size(session, Duration::from_secs(8)));
    if report["kind"] == "ready" {
        disposable(session, &mut report);
    }
    crate::protocol::bounded(report, 32 * 1024)
}

/// How it stands; None when it may go.
fn look(asked: &Asked, data: &Path, report: &mut Value) -> Result<Option<Kept>> {
    let session = &asked.session;
    let kept = |code, why: &str| {
        Ok(Some(Kept {
            code,
            why: why.into(),
        }))
    };
    if let Some(why) = &asked.pending {
        return kept("cleanup_intent_present", why);
    }
    let deadline = Instant::now() + Duration::from_secs(30);
    asked.repository.validate_directories()?;
    let root = loss::project(&asked.repository, deadline)?;
    let own = format!("refs/heads/{}", session.branch);
    let (target, source) = match &asked.target {
        Some(target) => (target.clone(), "requested"),
        None => target(&root, asked.merged_into.as_deref(), &own)?,
    };
    report["target_ref"] = json!(target);
    report["target_source"] = json!(source);
    let exact = target != own
        && target.starts_with("refs/heads/")
        && integration::target_ref(&target)? == target
        && !root.status_bytes(&["check-ref-format", &target], 4096)?.0;
    // A symbolic branch would lend another ref's commits.
    let direct = exact
        && root
            .status_bytes(&["symbolic-ref", "--quiet", &target], 4096)?
            .0;
    let Some(commit) = direct
        .then(|| integration::commit(&root, &target))
        .transpose()?
        .flatten()
    else {
        return kept(
            "target_invalid",
            "that isn't a local branch its work could be merged into",
        );
    };
    report["target_commit"] = json!(commit);
    let repository = Some(&asked.repository);
    let loss = loss::look(session, repository, data, asked.made, deadline)?;
    report["workspace_head"] = json!(loss.head);
    loss.unmerged(&root, &target)
}

/// The ignored files and folders that go with it, largest first, as far as they are
/// measured in a moment.
fn disposable(session: &Session, report: &mut Value) {
    let deadline = Instant::now() + Duration::from_secs(8);
    let workspace = Path::new(&session.workspace);
    let list = |args: &[&str]| -> Result<Vec<PathBuf>> {
        let listed = GitReader::until(workspace, deadline)?.bytes(args)?;
        Ok(listed
            .split(|b| *b == 0)
            .filter_map(|name| std::str::from_utf8(name).ok())
            .map(|name| PathBuf::from(name.trim_end_matches('/')))
            .filter(|name| !name.as_os_str().is_empty())
            .collect())
    };
    let ignored = [
        "ls-files",
        "-z",
        "--others",
        "--ignored",
        "--exclude-standard",
        "--directory",
    ];
    let untracked = ["ls-files", "-z", "--others", "--exclude-standard"];
    let mut found: BTreeSet<PathBuf> = list(&ignored).unwrap_or_default().into_iter().collect();
    found.extend(
        list(&untracked)
            .unwrap_or_default()
            .into_iter()
            .filter(|p| litter(p)),
    );
    let mut listed: Vec<(PathBuf, Usage)> = Vec::new();
    let mut omitted = 0;
    let folders = found.clone();
    for path in found {
        // In a folder listed whole.
        if path.ancestors().skip(1).any(|up| folders.contains(up)) {
            continue;
        }
        let at = workspace.join(&path);
        let usage = match fs::symlink_metadata(&at) {
            Ok(meta) if meta.is_dir() => files::measure(&at, deadline).ok(),
            Ok(meta) => Some(Usage {
                bytes: meta.len(),
                entries: 0,
            }),
            Err(_) => None,
        };
        match usage {
            Some(usage) => listed.push((path, usage)),
            None => omitted += 1,
        }
    }
    listed.sort_by(|a, b| b.1.bytes.cmp(&a.1.bytes).then_with(|| a.0.cmp(&b.0)));
    omitted += listed.len().saturating_sub(DISPOSABLE_LISTED);
    let bytes: u64 = listed.iter().map(|(_, usage)| usage.bytes).sum();
    report["disposable_omitted"] = json!(omitted);
    report["disposable_bytes"] = json!(bytes);
    report["disposable"] = listed
        .iter()
        .take(DISPOSABLE_LISTED)
        .map(|(path, usage)| {
            json!({"path":path.to_string_lossy(),"bytes":usage.bytes,"entries":usage.entries,
                "kind":if litter(path) {"litter"} else {"ignored"}})
        })
        .collect();
}

/// The branch a cleanup checks against when none was named: where Noon merged
/// the task, while that is still a branch, else the one checked out, else main.
/// Never `own`, the task's branch: the project may have that one checked out.
pub(crate) fn target(
    root: &GitReader,
    merged_into: Option<&str>,
    own: &str,
) -> Result<(String, &'static str)> {
    if let Some(target) = merged_into {
        if target != own
            && target.starts_with("refs/heads/")
            && integration::target_ref(target)? == target
            && integration::commit(root, target)?.is_some()
        {
            return Ok((target.to_owned(), "merged_into"));
        }
    }
    let (detached, head, truncated) =
        root.status_bytes(&["symbolic-ref", "--quiet", "HEAD"], 4096)?;
    if !detached && !truncated {
        let head = std::str::from_utf8(&head)?.trim_end_matches('\n');
        if head != own
            && head.starts_with("refs/heads/")
            && integration::target_ref(head)? == head
            && integration::commit(root, head)?.is_some()
        {
            return Ok((head.to_owned(), "checked_out"));
        }
    }
    for name in ["refs/heads/main", "refs/heads/master"] {
        if integration::commit(root, name)?.is_some() {
            return Ok((name.to_owned(), "default"));
        }
    }
    bail!("the project has no branch to check its work against")
}
/// The branch Noon last merged this task into.
pub(crate) fn merged_into(conn: &Connection, session_id: &str) -> Result<Option<String>> {
    Ok(conn
        .query_row(
            "SELECT target_ref FROM integrations WHERE session_id=?1 AND state='completed' \
             ORDER BY updated_at DESC, request_id LIMIT 1",
            [session_id],
            |r| r.get(0),
        )
        .optional()?)
}
