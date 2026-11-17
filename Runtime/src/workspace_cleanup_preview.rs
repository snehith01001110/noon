//! Advisory cleanup eligibility only. No locks, journal, index writes or removal.
//!
//! CL1: with full-trace cleanup (request version 2, and every advisory
//! preview), Git-ignored files and folders, `.DS_Store` files, Claude Code's
//! `.claude/settings.local.json` and empty folders no longer refuse cleanup.
//! They are listed with their sizes and removed with the workspace.
//! Uncommitted, staged and untracked (not ignored) files still refuse it.
use crate::{
    database::Session,
    inspection::check_cancelled,
    integration,
    repository_identity::{self, Repository},
    review::GitReader,
    workspace_lifecycle,
    workspace_reconciliation::{equal, session, text, DatabaseFiles},
};
use anyhow::{bail, Context, Result};
use iso_code::restricted::{OwnerIntent, OwnerRecord, OWNER_KEY};
use rusqlite::{Connection, OpenFlags, OptionalExtension};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    io::Read,
    os::unix::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

#[derive(Debug)]
struct Refusal(&'static str, &'static str);
impl std::fmt::Display for Refusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.1)
    }
}
impl std::error::Error for Refusal {}
fn refuse(reason: &'static str, message: &'static str) -> anyhow::Error {
    Refusal(reason, message).into()
}

// File identity/stat inventory detects evidence changing during diagnostics.
// Raw no-filter blob hashes below independently check index-cached contents.
type Stat = (u64, u64, u64, u32, i64, i64, i64, i64);
type Inventory = BTreeMap<PathBuf, Stat>;
pub(crate) struct CleanupAdmission {
    pub(crate) tree: crate::workspace_cleanup_files::Tree,
    pub(crate) administration: AdministrativeProof,
    /// Entries inside disposable folders, removed without their own manifest.
    pub(crate) disposable_entries: u64,
}
/// Listed disposable entries, at most; the rest are counted.
const DISPOSABLE_LISTED: usize = 64;
/// Files that tools write into every checkout, never work: Finder's folder
/// settings anywhere, and Claude Code's per-checkout permission choices.
fn litter(path: &Path) -> bool {
    path.file_name() == Some(std::ffi::OsStr::new(".DS_Store"))
        || path == Path::new(".claude/settings.local.json")
}

// Carry the evidence that admitted raw files/index/HEAD through every effect.
// The workspace manifest alone cannot detect a new Git operation or index edit.
pub(crate) struct AdministrativeProof {
    evidence: BTreeMap<PathBuf, Option<Stat>>,
    operation_directories: Vec<PathBuf>,
    deadline: Instant,
}
impl AdministrativeProof {
    pub(crate) fn extend_deadline(&mut self, deadline: Instant) {
        self.deadline = self.deadline.max(deadline);
    }
    pub(crate) fn validate(&self) -> Result<()> {
        for (path, expected) in &self.evidence {
            check_cancelled()?;
            if Instant::now() >= self.deadline {
                bail!("Cleanup administration check exceeded its deadline; retained");
            }
            let current = match fs::symlink_metadata(path) {
                Ok(m) if m.is_dir() || m.is_file() && m.nlink() == 1 => Some(stat(&m)),
                Ok(_) => bail!("Original Git administrative evidence changed; retained"),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
                Err(e) => return Err(e.into()),
            };
            if &current != expected {
                bail!("Original Git reference/index/configuration evidence changed; retained");
            }
        }
        for directory in &self.operation_directories {
            check_cancelled()?;
            operations(directory)?;
        }
        Ok(())
    }
}
fn stat(m: &fs::Metadata) -> Stat {
    (
        m.dev(),
        m.ino(),
        m.len(),
        m.mode(),
        m.mtime(),
        m.mtime_nsec(),
        m.ctime(),
        m.ctime_nsec(),
    )
}
/// LF2: tracked files whose bytes differ from their index blob only because
/// Git LFS put the content in place of its pointer. Each must hold exactly the
/// content its pointer names (size and SHA-256, checked without running Git
/// LFS), and the repository's own Git LFS storage must hold an identical copy
/// (checked the same way), so removing the workspace loses nothing. The hashing stops 5 s
/// before the preview's deadline and continues at the next check.
fn lfs_content_kept(
    workspace: &GitReader,
    common: &Path,
    checkout: &Path,
    before: &Inventory,
    files: &[(&PathBuf, &String)],
    deadline: Instant,
) -> Result<()> {
    if files.is_empty() {
        return Ok(());
    }
    let pointers =
        workspace.lfs_pointer_blobs(files.iter().map(|(_, oid)| (*oid).clone()).collect())?;
    let hashing = deadline
        .checked_sub(Duration::from_secs(5))
        .unwrap_or(deadline);
    for (path, oid) in files {
        let pointer = pointers.get(*oid).ok_or_else(|| {
            refuse(
                "workspace_dirty",
                "Workspace bytes differ from the saved index or require content conversion; retained",
            )
        })?;
        let mut file = fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(checkout.join(path))?;
        let metadata = file.metadata()?;
        let seen = before
            .get(*path)
            .context("Tracked file is absent; retained")?;
        if !metadata.is_file() || (metadata.dev(), metadata.ino()) != (seen.0, seen.1) {
            bail!("{} changed during the check; refresh", path.display());
        }
        let key = (checkout.to_owned(), path.as_os_str().as_bytes().to_vec());
        let hex: String = pointer.oid.iter().map(|b| format!("{b:02x}")).collect();
        let stored = common
            .join("lfs/objects")
            .join(&hex[0..2])
            .join(&hex[2..4])
            .join(&hex);
        if !lfs_holds(&mut file, key, pointer, hashing)? {
            return Err(refuse(
                "workspace_dirty",
                "A Git LFS file differs from its committed content; retained",
            ));
        }
        // The stored copy is checked as strictly: it is what remains.
        let kept = match fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(&stored)
        {
            Ok(mut copy) if copy.metadata()?.is_file() => {
                lfs_holds(&mut copy, (stored.clone(), Vec::new()), pointer, hashing)?
            }
            _ => false,
        };
        if !kept {
            return Err(refuse(
                "lfs_content_missing",
                "A Git LFS file's content isn't in the repository's Git LFS storage; retained",
            ));
        }
    }
    Ok(())
}
/// Whether `file` holds the pointer's content; running out of time is a refusal
/// to check again (the hashing continues where it stopped).
fn lfs_holds(
    file: &mut fs::File,
    key: (PathBuf, Vec<u8>),
    pointer: &crate::lfs::Pointer,
    deadline: Instant,
) -> Result<bool> {
    match crate::lfs::matches(file, key, pointer, deadline) {
        Err(_) if Instant::now() >= deadline => Err(refuse(
            "lfs_checking",
            "Git LFS files are still being checked; check again to continue",
        )),
        other => other,
    }
}
fn retention_lock(git_dir: &Path) -> Result<()> {
    let file = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC)
        .open(git_dir.join("locked"))?;
    let meta = file.metadata()?;
    if !meta.is_file() || meta.nlink() != 1 || meta.len() > 128 {
        return Err(refuse(
            "retention_lock_uncertain",
            "The original Noon retention lock is unavailable; retained",
        ));
    }
    let mut bytes = Vec::new();
    file.take(129).read_to_end(&mut bytes)?;
    if bytes != b"Atlas workspace: retain until explicitly reviewed\n" {
        return Err(refuse(
            "retention_lock_uncertain",
            "Git lock reason differs from Noon retention; manual lock retained",
        ));
    }
    Ok(())
}
/// Cheap named evidence protects earlier Git observations while later commands
/// are still running. No Git command follows its final comparison.
fn configuration_paths(reader: &GitReader) -> Result<BTreeSet<PathBuf>> {
    let mut paths = BTreeSet::new();
    // Origins are requested without values: no credential/config payload is
    // copied into the preview. Include files and conditional sources are pinned.
    let origins = reader.bytes(&["config", "--null", "--name-only", "--show-origin", "--list"])?;
    let body = origins
        .strip_suffix(&[0])
        .context("Incomplete configuration origins")?;
    let fields: Vec<_> = body.split(|b| *b == 0).collect();
    if fields.len() % 2 != 0 {
        bail!("Ambiguous configuration origins; retained");
    }
    for pair in fields.chunks_exact(2) {
        check_cancelled()?;
        if pair[0] == b"command line:" {
            continue;
        }
        let path = pair[0]
            .strip_prefix(b"file:")
            .context("Unsupported configuration origin; retained")?;
        let path = PathBuf::from(std::str::from_utf8(path)?);
        paths.insert(if path.is_absolute() {
            path
        } else {
            reader.root.join(path)
        });
        if paths.len() > 512 {
            bail!("Configuration source inventory exceeds its limit; retained");
        }
    }
    // A comments-only or absent included file emits no origin above. Pin every
    // declared include path as well, including conservative inactive contexts.
    // Only include-path values are read, never credentials or unrelated values.
    let (missing, includes, truncated) = reader.status_bytes(
        &[
            "config",
            "--includes",
            "--null",
            "--show-origin",
            "--path",
            "--get-regexp",
            r"^(include\.path|includeif\..*\.path)$",
        ],
        4 * 1024 * 1024,
    )?;
    if truncated || missing && !includes.is_empty() {
        bail!("Include source inventory is unavailable; retained");
    }
    if !includes.is_empty() {
        let fields = includes
            .strip_suffix(&[0])
            .context("Incomplete include source records")?
            .split(|b| *b == 0)
            .collect::<Vec<_>>();
        if fields.len() % 2 != 0 {
            bail!("Ambiguous include source records; retained");
        }
        for pair in fields.chunks_exact(2) {
            check_cancelled()?;
            let origin = pair[0]
                .strip_prefix(b"file:")
                .context("Unsupported include origin; retained")?;
            let origin = PathBuf::from(std::str::from_utf8(origin)?);
            let origin = if origin.is_absolute() {
                origin
            } else {
                reader.root.join(origin)
            };
            let newline = pair[1]
                .iter()
                .position(|b| *b == b'\n')
                .context("Incomplete include path; retained")?;
            let (key, value) = pair[1].split_at(newline);
            let value = &value[1..];
            if !(key == b"include.path"
                || key.starts_with(b"includeif.") && key.ends_with(b".path"))
                || value.is_empty()
            {
                bail!("Ambiguous include path; retained");
            }
            // Git --path performs tilde/runtime-prefix expansion. Relative
            // includes resolve against their originating config directory.
            let path = PathBuf::from(std::str::from_utf8(value)?);
            paths.insert(if path.is_absolute() {
                path
            } else {
                origin
                    .parent()
                    .context("Include origin directory is unavailable")?
                    .join(path)
            });
            if paths.len() > 512 {
                bail!("Configuration source inventory exceeds its limit; retained");
            }
        }
    }
    // Capture absent default files as well: newly created configuration or
    // attributes must not appear after an earlier clean diagnostic unnoticed.
    // Git var frames paths with LF, without escaping significant pathname LF.
    // Global config can legitimately contain two paths. Reject LF in its two
    // inherited path inputs so one filename cannot masquerade as that pair.
    // Cleanup's GitReader removes GIT_* configuration overrides; HOME and XDG
    // remain inherited. Other whitespace is part of the filename and retained.
    for name in ["HOME", "XDG_CONFIG_HOME"] {
        if std::env::var_os(name).is_some_and(|value| value.as_bytes().contains(&b'\n')) {
            bail!("Ambiguous configuration or attribute source paths; retained");
        }
    }
    // PL25: Git before 2.42 has no `git var` for these (Debian 12's 2.39): Noon
    // works out where Git looks itself, a superset of Git's own answer.
    if !git_var_knows_sources(reader) {
        for path in default_sources(reader)? {
            check_cancelled()?;
            paths.insert(path);
        }
        if paths.len() > 512 {
            bail!("Configuration source inventory exceeds its limit; retained");
        }
        return Ok(paths);
    }
    for name in [
        "GIT_CONFIG_SYSTEM",
        "GIT_CONFIG_GLOBAL",
        "GIT_ATTR_SYSTEM",
        "GIT_ATTR_GLOBAL",
    ] {
        let raw = reader.bytes(&["var", name])?;
        let body = raw
            .strip_suffix(b"\n")
            .context("Incomplete configuration or attribute source paths; retained")?;
        let body = std::str::from_utf8(body)?;
        // Remove exactly the framing LF, and do not use lines(): it also strips
        // a significant CR before LF. A single-path record containing LF is
        // ambiguous and refused rather than pinning a different file.
        let lines: Vec<_> = body.split('\n').collect();
        if lines.is_empty()
            || lines.len() > if name == "GIT_CONFIG_GLOBAL" { 2 } else { 1 }
            || lines.iter().any(|p| p.is_empty() || p.contains('\0'))
        {
            bail!("Ambiguous configuration or attribute source paths; retained");
        }
        for path in lines {
            check_cancelled()?;
            let path = PathBuf::from(path);
            paths.insert(if path.is_absolute() {
                path
            } else {
                reader.root.join(path)
            });
            if paths.len() > 512 {
                bail!("Configuration source inventory exceeds its limit; retained");
            }
        }
    }
    Ok(paths)
}

/// Whether this Git answers `git var GIT_CONFIG_SYSTEM` (2.42 and later). Debug
/// builds can pretend it doesn't (`ATLAS_TEST_GIT_VAR_UNSUPPORTED`), so the fallback
/// is tested on any Git.
fn git_var_knows_sources(reader: &GitReader) -> bool {
    #[cfg(debug_assertions)]
    if std::env::var_os("ATLAS_TEST_GIT_VAR_UNSUPPORTED").is_some() {
        return false;
    }
    reader
        .status_bytes(&["var", "GIT_CONFIG_SYSTEM"], 64 * 1024)
        .is_ok_and(|(failed, _, _)| !failed)
}

/// PL25: the configuration and attribute files Git reads by default, as Git before
/// 2.42 can't say: the system's (`/etc`, as Apple's and the distributions' Git use,
/// and `<prefix>/etc` of a Git built from source, from its exec path), the user's
/// (`~/.gitconfig`, `$XDG_CONFIG_HOME/git/config`, else `~/.config/git/config`), the
/// system's and the user's attributes, and `core.attributesFile` when set. Pinning
/// more files than Git reads only makes the proof stricter.
fn default_sources(reader: &GitReader) -> Result<Vec<PathBuf>> {
    let absolute = |name: &str| {
        std::env::var_os(name)
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
    };
    let home = absolute("HOME").context("No home folder to find Git's settings; retained")?;
    let xdg = absolute("XDG_CONFIG_HOME").unwrap_or_else(|| home.join(".config"));
    let mut paths = vec![
        home.join(".gitconfig"),
        xdg.join("git/config"),
        xdg.join("git/attributes"),
        PathBuf::from("/etc/gitconfig"),
        PathBuf::from("/etc/gitattributes"),
    ];
    let exec = reader.text(&["--exec-path"])?;
    if let Some(prefix) = Path::new(exec.trim()).parent().and_then(Path::parent) {
        paths.push(prefix.join("etc/gitconfig"));
        paths.push(prefix.join("etc/gitattributes"));
    }
    let (unset, attributes, truncated) = reader.status_bytes(
        &["config", "--path", "--get", "core.attributesFile"],
        64 * 1024,
    )?;
    if truncated {
        bail!("Ambiguous configuration or attribute source paths; retained");
    }
    if !unset {
        let value = std::str::from_utf8(attributes.strip_suffix(b"\n").unwrap_or(&attributes))?;
        if value.is_empty() || value.contains('\n') || value.contains('\0') {
            bail!("Ambiguous configuration or attribute source paths; retained");
        }
        let path = PathBuf::from(value);
        paths.push(if path.is_absolute() {
            path
        } else {
            reader.root.join(path)
        });
    }
    Ok(paths)
}

fn administrative_evidence(
    common: &Path,
    workspace_git: &Path,
    root_git: &Path,
    root: &Path,
    target: &str,
    branch: &str,
    configuration: &BTreeSet<PathBuf>,
) -> Result<BTreeMap<PathBuf, Option<Stat>>> {
    let mut paths = BTreeSet::from([
        common.to_owned(),
        common.join("packed-refs"),
        common.join("packed-refs.lock"),
        common.join("config"),
        common.join("config.worktree"),
        common.join("info/attributes"),
        // A registered root may itself be a linked worktree. Its .git pointer
        // and both administrative pointers must survive the final diagnostics.
        root.join(".git"),
    ]);
    paths.extend(configuration.iter().cloned());
    for dir in [workspace_git, root_git] {
        paths.insert(dir.to_owned());
        for name in [
            "HEAD",
            "gitdir",
            "commondir",
            "index",
            "locked",
            "HEAD.lock",
            "index.lock",
            "config",
            "config.worktree",
            "info/attributes",
        ] {
            paths.insert(dir.join(name));
        }
    }
    for name in [target.to_owned(), format!("refs/heads/{branch}")] {
        let mut relative = PathBuf::new();
        for component in Path::new(&name).components() {
            if !matches!(component, std::path::Component::Normal(_)) {
                bail!("Invalid exact ref evidence; retained");
            }
            relative.push(component);
            paths.insert(common.join(&relative));
        }
        let mut lock = common.join(relative).into_os_string();
        lock.push(".lock");
        paths.insert(PathBuf::from(lock));
    }
    let mut evidence = BTreeMap::new();
    for path in paths {
        check_cancelled()?;
        let value = match fs::symlink_metadata(&path) {
            Ok(_) if path.file_name().and_then(|name| name.to_str()).is_some_and(|name| name.ends_with(".lock")) => return Err(refuse("git_operation", "A Git reference or administrative lock is present; retained")),
            Ok(m) if m.is_dir() || m.is_file() && m.nlink() == 1 => Some(stat(&m)),
            Ok(_) => bail!("Git administrative evidence is not an original regular file or directory; retained"),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
            Err(e) => return Err(e.into()),
        };
        evidence.insert(path, value);
    }
    Ok(evidence)
}
const INVENTORY_LIMIT: usize = 200_000;
const INVENTORY_NAMES: usize = 32 * 1024 * 1024;
/// Every entry outside `disposable` folders; a disposable entry itself is
/// recorded but neither descended into nor refused for its type.
fn inventory(path: &Path, deadline: Instant, disposable: &BTreeSet<PathBuf>) -> Result<Inventory> {
    let mut result = BTreeMap::new();
    let mut pending = vec![path.to_owned()];
    let mut name_bytes = 0;
    while let Some(dir) = pending.pop() {
        check_cancelled()?;
        if Instant::now() >= deadline
            || result.len() > INVENTORY_LIMIT
            || name_bytes > INVENTORY_NAMES
        {
            bail!("Cleanup inventory exceeds its bounded inspection budget; retained");
        }
        for item in fs::read_dir(dir)? {
            check_cancelled()?;
            if Instant::now() >= deadline
                || result.len() >= INVENTORY_LIMIT
                || name_bytes > INVENTORY_NAMES
            {
                bail!("Cleanup inventory exceeds its bounded inspection budget; retained");
            }
            let p = item?.path();
            let relative = p.strip_prefix(path)?.to_owned();
            let m = fs::symlink_metadata(&p)?;
            if disposable.contains(&relative) {
                name_bytes += relative.as_os_str().len();
                result.insert(relative, stat(&m));
                continue;
            }
            if m.is_symlink() || !(m.is_file() || m.is_dir()) || m.is_file() && m.nlink() != 1 {
                return Err(refuse(
                    "filesystem_uncertain",
                    "Symlink, special or shared file evidence requires manual inspection; retained",
                ));
            }
            name_bytes += relative.as_os_str().len();
            result.insert(relative, stat(&m));
            if m.is_dir() {
                if p.join(".git").symlink_metadata().is_ok() {
                    return Err(refuse(
                        "nested_repository",
                        "A nested repository is retained; cleanup is unavailable",
                    ));
                }
                pending.push(p);
            }
        }
    }
    Ok(result)
}

fn operations(git_dir: &Path) -> Result<()> {
    for name in [
        "MERGE_HEAD",
        "CHERRY_PICK_HEAD",
        "REVERT_HEAD",
        "rebase-apply",
        "rebase-merge",
        "sequencer",
        "BISECT_LOG",
        "index.lock",
        "HEAD.lock",
    ] {
        match fs::symlink_metadata(git_dir.join(name)) {
            Ok(_) => {
                return Err(refuse(
                    "git_operation",
                    "Git operation or lock evidence is present; retained",
                ))
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.into()),
        }
    }
    Ok(())
}

fn bound_sqlite_reads(conn: &Connection, deadline: Instant) -> Result<()> {
    // A busy timeout bounds lock waits, not SQLite's own virtual machine.
    // Keep every query on this read-only worker connection within the same
    // inspection deadline and cancellation scope, including corrupt schemas.
    conn.progress_handler(
        1000,
        Some(move || Instant::now() >= deadline || check_cancelled().is_err()),
    )?;
    Ok(())
}

/// Advisory eligibility. Without `target`, the branch the task was merged
/// into is used, else the project's checked-out branch, else main or master.
pub fn preview(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
    target: Option<String>,
) -> Result<Value> {
    Ok(preview_inner(
        expected,
        repository,
        data,
        files,
        target,
        None,
        false,
        true,
        Instant::now() + Duration::from_secs(30),
    )?
    .0)
}

/// `full_trace` (request version 2) lists ignored and litter entries for
/// removal; otherwise any entry outside the tracked tree refuses, as in R1.
#[allow(clippy::too_many_arguments)] // Original inputs plus internal manifest/journal proof.
pub(crate) fn for_cleanup(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
    target: String,
    journal: Option<String>,
    full_trace: bool,
    deadline: Instant,
) -> Result<(Value, Option<CleanupAdmission>)> {
    preview_inner(
        expected,
        repository,
        data,
        files,
        Some(target),
        journal,
        true,
        full_trace,
        deadline,
    )
}

/// The branch a cleanup checks against when none was named.
fn default_target(
    conn: &Connection,
    root: &GitReader,
    session_id: &str,
) -> Result<(String, &'static str)> {
    let merged: Option<String> = conn
        .query_row(
            "SELECT target_ref FROM integrations WHERE session_id=?1 AND state='completed' \
             ORDER BY updated_at DESC, request_id LIMIT 1",
            [session_id],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(target) = merged {
        if target.starts_with("refs/heads/")
            && integration::target_ref(&target)? == target
            && integration::commit(root, &target)?.is_some()
        {
            return Ok((target, "merged_into"));
        }
    }
    let (detached, head, truncated) =
        root.status_bytes(&["symbolic-ref", "--quiet", "HEAD"], 4096)?;
    if !detached && !truncated {
        let head = std::str::from_utf8(&head)?.trim_end_matches('\n');
        if head.starts_with("refs/heads/")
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
    Err(refuse(
        "target_invalid",
        "No local branch to check this workspace against; name one",
    ))
}

#[allow(clippy::too_many_arguments)] // Original inputs plus internal manifest/journal proof.
fn preview_inner(
    expected: Session,
    repository: Repository,
    data: &Path,
    files: DatabaseFiles,
    requested_target: Option<String>,
    allowed_journal: Option<String>,
    capture_manifest: bool,
    full_trace: bool,
    deadline: Instant,
) -> Result<(Value, Option<CleanupAdmission>)> {
    let mut manifest = None;
    let mut admission = None;
    let mut disposable_entries = 0;
    let mut report = json!({"version":1,"session_id":expected.id,"workspace":expected.workspace,
        "branch":expected.branch,"base_commit":expected.base_commit,"target_ref":requested_target,
        "target_source":if requested_target.is_some() {"requested"} else {"unresolved"},
        "workspace_head":null,"target_commit":null,"kind":"unavailable","eligible":false,
        "reason":"evidence_unavailable","message":"Workspace evidence is unavailable; retained",
        "workspace_bytes":null,"disposable":[],"disposable_omitted":0,"disposable_bytes":0,
        "mutation_performed":false,"cleanup_authorized":false,"observed_at":crate::protocol::now()});
    let checked: Result<()> = (|| {
        check_cancelled()?;
        files.validate_files()?;
        let conn = Connection::open_with_flags(
            data.join("atlas.sqlite3"),
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NOFOLLOW,
        )?;
        bound_sqlite_reads(&conn, deadline)?;
        files.validate_connection(&conn)?;
        DatabaseFiles::preserve_sidecars(&conn)?;
        conn.busy_timeout(Duration::from_secs(2))?;
        let (current, original_session) = session(&conn, &expected)?;
        // Size for display only, whatever the outcome; never authority.
        if !capture_manifest {
            if let Ok(usage) = crate::workspace_cleanup_files::measure(
                Path::new(&current.workspace),
                Path::new(""),
                deadline,
                false,
            ) {
                report["workspace_bytes"] = json!(usage.bytes);
            }
        }
        if current.base_commit != expected.base_commit
            || current.state != expected.state
            || current.archived != expected.archived
        {
            bail!("Session baseline or lifecycle changed during preview; retained");
        }
        if !equal(
            &repository_identity::load_record(&conn, &current.project_id)?,
            &repository,
        )? {
            bail!("Original project proof changed; retained");
        }
        let conflicts: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM integrations WHERE state IN ('requested','merging'))",
            [],
            |r| r.get(0),
        )?;
        if conflicts {
            return Err(refuse(
                "operation_busy",
                "An integration operation is unfinished; retained",
            ));
        }
        if text(&conn, &format!("workspace_cleanup:{}", current.id))? != allowed_journal {
            return Err(refuse(
                "cleanup_intent_present",
                "An earlier cleanup intent needs its separate recovery flow; retained",
            ));
        }
        repository.validate_until(deadline)?;
        let binding = workspace_lifecycle::binding(&conn, &current.id)?.context(
            "Original historical workspace proof is required; no current occupant was adopted",
        )?;
        if !binding.agrees(
            Path::new(&current.workspace),
            &format!("refs/heads/{}", current.branch),
        ) {
            bail!("Historical workspace proof contradicts the session; retained");
        }
        binding.validate_locked_until(&repository, deadline)?;
        let intent = OwnerIntent::capture(
            &current.id,
            &current.project_id,
            data,
            repository.root(),
            repository.common(),
        )?;
        let entry = iso_code::restricted::retained_entry(&intent)?
            .context("Original retained ISO metadata is unavailable")?;
        let owner: OwnerRecord = serde_json::from_value(
            entry
                .extra
                .get(OWNER_KEY)
                .context("Original Noon owner is required")?
                .clone(),
        )?;
        owner.validate_metadata()?;
        owner.intent.validate()?;
        let mut comparable = intent.clone();
        comparable.extra = owner.intent.extra.clone();
        // RID1: the same directories by path and inode, whatever the device number.
        if !owner.intent.same_owner(&comparable)
            || entry.state != iso_code::types::WorktreeState::Locked
            || entry.path != current.workspace
            || entry.branch != current.branch
            || owner.base_commit != entry.base_commit
            || current.base_commit.as_deref() != Some(&owner.base_commit)
        {
            bail!("Original owner, data, branch, baseline or Locked lifecycle disagrees; retained");
        }
        let root = GitReader::original_objects_until(repository.root(), deadline)?;
        let workspace = GitReader::original_objects_until(Path::new(&current.workspace), deadline)?;
        let mut configuration = configuration_paths(&root)?;
        configuration.extend(configuration_paths(&workspace)?);
        let target = match requested_target {
            Some(target) => target,
            None => {
                let (target, source) = default_target(&conn, &root, &current.id)?;
                report["target_ref"] = json!(target);
                report["target_source"] = json!(source);
                target
            }
        };
        if target == format!("refs/heads/{}", current.branch) {
            return Err(refuse(
                "target_invalid",
                "A task's work is never merged into its own branch; name the branch it was merged into",
            ));
        }
        if !target.starts_with("refs/heads/") || integration::target_ref(&target)? != target {
            return Err(refuse(
                "target_invalid",
                "Cleanup preview requires an exact local branch ref",
            ));
        }
        root.bytes(&["check-ref-format", &target])?;
        operations(binding.git_dir())?;
        let root_git_dir = PathBuf::from(root.text(&["rev-parse", "--absolute-git-dir"])?);
        let root_git_identity = fs::symlink_metadata(&root_git_dir)?;
        if !root_git_identity.is_dir() {
            bail!("Root Git directory identity is unavailable; retained");
        }
        operations(&root_git_dir)?;
        operations(repository.common())?;
        let administrative_before = administrative_evidence(
            repository.common(),
            binding.git_dir(),
            &root_git_dir,
            repository.root(),
            &target,
            &current.branch,
            &configuration,
        )?;
        retention_lock(binding.git_dir())?;
        // Snapshot the named leaves before resolving their commits. Symbolic
        // branches can redirect into remote refs or unsnapshotted destinations;
        // refuse them rather than borrowing that destination's authority.
        for (reference, reason) in [
            (target.clone(), "target_invalid"),
            (format!("refs/heads/{}", current.branch), "branch_uncertain"),
        ] {
            let (direct, output, truncated) =
                root.status_bytes(&["symbolic-ref", "--quiet", &reference], 4096)?;
            if !direct || !output.is_empty() || truncated {
                return Err(refuse(
                    reason,
                    "Cleanup requires direct local branch refs; symbolic branches are retained",
                ));
            }
        }
        let target_commit = integration::commit(&root, &target)?
            .context("The exact local target branch is unavailable")?;
        let head = workspace.text(&["rev-parse", "--verify", "HEAD^{commit}"])?;
        crate::review::validate_oid(&head)?;
        report["workspace_head"] = json!(head);
        report["target_commit"] = json!(target_commit);
        // LF2: Git LFS files are checked against their pointers below; any other
        // filter needs manual inspection.
        let filtered = workspace.filter_attributes()?;
        if filtered.values().any(|value| value != b"lfs") {
            return Err(refuse("content_filter", "Tracked content has a filter attribute; cleanup requires manual inspection without executing it"));
        }
        // Ignored entries (a whole ignored folder is one entry) and litter.
        let mut disposable = BTreeSet::new();
        if full_trace {
            let parse = |raw: Vec<u8>| -> Result<Vec<PathBuf>> {
                raw.split(|b| *b == 0)
                    .filter(|x| !x.is_empty())
                    .map(|record| {
                        let text = std::str::from_utf8(record)
                            .context("Non-UTF8 ignored path needs manual inspection")?;
                        let path = PathBuf::from(text.trim_end_matches('/'));
                        if path.as_os_str().is_empty()
                            || path
                                .components()
                                .any(|c| !matches!(c, std::path::Component::Normal(_)))
                            || path == Path::new(".git")
                        {
                            bail!("Invalid ignored path evidence; retained");
                        }
                        Ok(path)
                    })
                    .collect()
            };
            disposable.extend(parse(workspace.bytes(&[
                "ls-files",
                "-z",
                "--others",
                "--ignored",
                "--exclude-standard",
                "--directory",
            ])?)?);
            disposable.extend(
                parse(workspace.bytes(&["ls-files", "-z", "--others", "--exclude-standard"])?)?
                    .into_iter()
                    .filter(|path| litter(path)),
            );
            // Git may list an ignored folder and a file inside it; the folder
            // is removed as a whole, so only the outermost entry is kept.
            let outer = disposable.clone();
            disposable.retain(|path| !path.ancestors().skip(1).any(|a| outer.contains(a)));
        }
        if capture_manifest {
            manifest = Some(crate::workspace_cleanup_files::Tree::capture(
                Path::new(&current.workspace),
                deadline,
                disposable.clone(),
            )?);
        }
        let before = inventory(Path::new(&current.workspace), deadline, &disposable)?;
        // Do not run status/diff on workspace contents: a new filter can be
        // configured after GitReader snapshots its overrides. Compare the exact
        // index to HEAD and raw no-filter bytes instead, with all filesystem
        // entries accounted for (including ignored and empty directories).
        let tree = workspace.bytes(&["ls-tree", "-r", "-z", "--full-tree", &head])?;
        let mut head_files = BTreeMap::new();
        for record in tree.split(|b| *b == 0).filter(|x| !x.is_empty()) {
            let (fields, path) = std::str::from_utf8(record)?
                .split_once('\t')
                .context("Invalid HEAD tree evidence")?;
            let parts: Vec<_> = fields.split(' ').collect();
            if parts.len() != 3 || !matches!(parts[0], "100644" | "100755") || parts[1] != "blob" {
                return Err(refuse(
                    "index_uncertain",
                    "Submodule, symlink or nonstandard HEAD tree is retained",
                ));
            }
            crate::review::validate_oid(parts[2])?;
            if head_files
                .insert(
                    PathBuf::from(path),
                    (parts[0].to_owned(), parts[2].to_owned()),
                )
                .is_some()
            {
                bail!("Ambiguous HEAD tree evidence; retained");
            }
        }
        let flags = workspace.bytes(&["ls-files", "-v", "-z"])?;
        if flags
            .split(|b| *b == 0)
            .filter(|x| !x.is_empty())
            .any(|x| !x.starts_with(b"H "))
        {
            return Err(refuse(
                "index_uncertain",
                "Skipped, assumed or nonstandard index evidence requires manual inspection",
            ));
        }
        let raw = workspace.bytes(&["ls-files", "--stage", "-z"])?;
        let mut tracked = BTreeMap::new();
        for record in raw.split(|b| *b == 0).filter(|x| !x.is_empty()) {
            let record = std::str::from_utf8(record)
                .context("Non-UTF8 tracked path needs manual inspection")?;
            let (fields, path) = record
                .split_once('\t')
                .context("Invalid tracked path evidence")?;
            let parts: Vec<_> = fields.split(' ').collect();
            if parts.len() != 3 || !matches!(parts[0], "100644" | "100755") || parts[2] != "0" {
                return Err(refuse(
                    "index_uncertain",
                    "Submodule, symlink, conflicted or nonstandard index evidence is retained",
                ));
            }
            crate::review::validate_oid(parts[1])?;
            let p = PathBuf::from(path);
            if head_files.get(&p) != Some(&(parts[0].to_owned(), parts[1].to_owned())) {
                return Err(refuse(
                    "workspace_dirty",
                    "Staged work differs from the exact HEAD tree; retained",
                ));
            }
            let observed = before.get(&p).context("Tracked file is absent; retained")?;
            // Git records the owner's execute bit as the canonical executable
            // mode. Group/other execute bits cannot substitute for that bit.
            let owner_executable = observed.3 & 0o100 != 0;
            if owner_executable != (parts[0] == "100755")
                || (!owner_executable && observed.3 & 0o011 != 0)
            {
                return Err(refuse(
                    "content_uncertain",
                    "Workspace executable mode differs from the saved index; retained",
                ));
            }
            if p.is_absolute()
                || p.components()
                    .any(|c| !matches!(c, std::path::Component::Normal(_)))
                || tracked.insert(p, parts[1].to_owned()).is_some()
            {
                bail!("Invalid or ambiguous tracked path; retained");
            }
        }
        if tracked.len() != head_files.len() {
            return Err(refuse(
                "workspace_dirty",
                "Staged deletions differ from the exact HEAD tree; retained",
            ));
        }
        // Disposable entries never hold tracked work.
        for path in &disposable {
            if tracked.keys().any(|t| t.starts_with(path)) {
                return Err(refuse(
                    "index_uncertain",
                    "An ignored folder holds a tracked file; retained",
                ));
            }
        }
        // Git status omits empty directories. Refuse any inventory entry outside
        // the exact tracked tree, except the original linked-worktree .git file.
        // Full-trace cleanup also admits disposable entries and folders.
        for (path, (_, _, _, mode, _, _, _, _)) in &before {
            if path == Path::new(".git")
                && mode & u32::from(libc::S_IFMT) == u32::from(libc::S_IFREG)
            {
                continue;
            }
            if full_trace
                && (disposable.contains(path)
                    || mode & u32::from(libc::S_IFMT) == u32::from(libc::S_IFDIR))
            {
                continue;
            }
            if mode & u32::from(libc::S_IFMT) == u32::from(libc::S_IFDIR) {
                if tracked.keys().any(|p| p.starts_with(path)) {
                    continue;
                }
            } else if tracked.contains_key(path) {
                continue;
            }
            return Err(refuse(if mode & u32::from(libc::S_IFMT) == u32::from(libc::S_IFDIR) { "untracked_content" } else { "workspace_dirty" }, "An untracked file or directory is retained, including ignored and empty directories"));
        }
        if tracked.keys().any(|p| !before.contains_key(p)) {
            return Err(refuse(
                "content_uncertain",
                "A tracked file is missing from the original checkout; retained",
            ));
        }
        let mut listed = Vec::new();
        let mut disposable_bytes = 0u64;
        for path in &disposable {
            let (_, _, len, mode, _, _, _, _) = before
                .get(path)
                .with_context(|| format!("{} changed during the check; refresh", path.display()))?;
            let usage = if mode & u32::from(libc::S_IFMT) == u32::from(libc::S_IFDIR) {
                crate::workspace_cleanup_files::measure(
                    &Path::new(&current.workspace).join(path),
                    path,
                    deadline,
                    true,
                )
                .map_err(|error| match error
                    .downcast_ref::<crate::workspace_cleanup_files::Uncleanable>(
                ) {
                    Some(reason) => anyhow::Error::new(Refusal(
                        "disposable_uncertain",
                        Box::leak(reason.0.clone().into_boxed_str()),
                    )),
                    None => error,
                })?
            } else {
                crate::workspace_cleanup_files::Usage {
                    bytes: *len,
                    entries: 0,
                }
            };
            disposable_entries += usage.entries;
            disposable_bytes = disposable_bytes.saturating_add(usage.bytes);
            listed.push((path.clone(), usage, litter(path)));
        }
        listed.sort_by(|a, b| b.1.bytes.cmp(&a.1.bytes).then_with(|| a.0.cmp(&b.0)));
        report["disposable_omitted"] = json!(listed.len().saturating_sub(DISPOSABLE_LISTED));
        report["disposable"] = Value::Array(
            listed
                .iter()
                .take(DISPOSABLE_LISTED)
                .map(|(path, usage, litter)| {
                    json!({"path":path.to_string_lossy(),"bytes":usage.bytes,
                        "entries":usage.entries,"kind":if *litter {"litter"} else {"ignored"}})
                })
                .collect(),
        );
        report["disposable_bytes"] = json!(disposable_bytes);
        let paths: Vec<_> = tracked.keys().collect();
        let mut lfs = Vec::new();
        for batch in paths.chunks(64) {
            let mut args = vec!["hash-object".to_owned(), "--no-filters".into(), "--".into()];
            args.extend(batch.iter().map(|p| format!("./{}", p.to_str().unwrap())));
            let args: Vec<_> = args.iter().map(String::as_str).collect();
            let hashes = workspace.text(&args)?;
            let values: Vec<_> = hashes.lines().collect();
            if values.len() != batch.len() {
                return Err(refuse("workspace_dirty", "Workspace bytes differ from the saved index or require content conversion; retained"));
            }
            for (path, hash) in batch.iter().zip(values) {
                if tracked[*path] == hash {
                    continue;
                }
                // Git LFS replaced its pointer with the content: checked below.
                if !filtered.contains_key(path.as_os_str().as_bytes()) {
                    return Err(refuse("workspace_dirty", "Workspace bytes differ from the saved index or require content conversion; retained"));
                }
                lfs.push((*path, &tracked[*path]));
            }
        }
        lfs_content_kept(
            &workspace,
            repository.common(),
            Path::new(&current.workspace),
            &before,
            &lfs,
            deadline,
        )?;
        let (unmerged, _, truncated) = root.status_bytes(
            &["merge-base", "--is-ancestor", &head, &target_commit],
            4096,
        )?;
        if truncated {
            bail!("Unexpected ancestry result; retained");
        }
        if unmerged {
            return Err(refuse(
                "unmerged_commits",
                "The exact workspace HEAD is not integrated into the named target commit; retained",
            ));
        }
        let (invalid_base, _, truncated) = workspace.status_bytes(
            &["merge-base", "--is-ancestor", &owner.base_commit, &head],
            4096,
        )?;
        if invalid_base || truncated {
            return Err(refuse(
                "baseline_conflict",
                "Workspace HEAD no longer retains its original creation ancestry; retained",
            ));
        }
        if workspace.text(&["rev-parse", "--verify", "HEAD^{commit}"])? != head
            || integration::commit(&root, &target)?.as_deref() != Some(&target_commit)
            || workspace.bytes(&["ls-files", "--stage", "-z"])? != raw
            || workspace.bytes(&["ls-files", "-v", "-z"])? != flags
        {
            bail!("Workspace files, HEAD or target changed during preview; refresh");
        }
        binding.validate_locked_until(&repository, deadline)?;
        if Path::new(&root.text(&["rev-parse", "--absolute-git-dir"])?) != root_git_dir {
            bail!("Root Git directory changed during preview; retained");
        }
        if GitReader::original_objects_until(Path::new(&current.workspace), deadline)?
            .filter_attributes()?
            != filtered
        {
            return Err(refuse(
                "content_filter",
                "Tracked content has a filter attribute during preview; retained",
            ));
        }
        let mut final_configuration = configuration_paths(&root)?;
        final_configuration.extend(configuration_paths(&workspace)?);
        if final_configuration != configuration {
            bail!("Git configuration or attribute source paths changed; refresh");
        }
        owner.intent.validate()?;
        if !equal(
            &iso_code::restricted::retained_entry(&intent)?,
            &Some(entry),
        )? || !equal(&session(&conn, &expected)?.1, &original_session)?
            || !equal(
                &repository_identity::load_record(&conn, &current.project_id)?,
                &repository,
            )?
            || !equal(
                &workspace_lifecycle::binding(&conn, &current.id)?,
                &Some(binding.clone()),
            )?
        {
            bail!("Original durable evidence changed during preview; refresh");
        }
        files.validate_connection(&conn)?;
        if conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM integrations WHERE state IN ('requested','merging'))",
            [],
            |r| r.get::<_, bool>(0),
        )? || text(&conn, &format!("workspace_cleanup:{}", current.id))? != allowed_journal
        {
            bail!("An integration or cleanup operation began during preview; retained");
        }
        operations(binding.git_dir())?;
        operations(&root_git_dir)?;
        operations(repository.common())?;
        if inventory(Path::new(&current.workspace), deadline, &disposable)? != before
            || administrative_evidence(
                repository.common(),
                binding.git_dir(),
                &root_git_dir,
                repository.root(),
                &target,
                &current.branch,
                &configuration,
            )? != administrative_before
        {
            bail!("Workspace files or original Git reference/index evidence changed during final diagnostics; refresh");
        }
        repository.validate_directories()?;
        binding.validate_directories()?;
        let final_root_git_identity = fs::symlink_metadata(&root_git_dir)?;
        if !final_root_git_identity.is_dir()
            || (final_root_git_identity.dev(), final_root_git_identity.ino())
                != (root_git_identity.dev(), root_git_identity.ino())
        {
            bail!("Root Git directory identity changed during preview; retained");
        }
        // These cheap operation checks follow all potentially slow Git/SQL
        // diagnostics. A new operation during any diagnostic stays ineligible.
        operations(binding.git_dir())?;
        operations(&root_git_dir)?;
        operations(repository.common())?;
        check_cancelled()?;
        if Instant::now() >= deadline {
            bail!("Cleanup preview exceeded its inspection deadline; retained");
        }
        if let Some(tree) = &manifest {
            tree.verify()?;
        }
        if let Some(tree) = manifest.take() {
            let administration = AdministrativeProof {
                evidence: administrative_before,
                operation_directories: vec![
                    binding.git_dir().to_owned(),
                    root_git_dir,
                    repository.common().to_owned(),
                ],
                deadline,
            };
            administration.validate()?;
            admission = Some(CleanupAdmission {
                tree,
                administration,
                disposable_entries,
            });
        }
        report["kind"] = json!("ready");
        report["eligible"] = json!(true);
        report["reason"] = json!("clean_integrated_owned");
        report["message"] = json!(if disposable.is_empty() {
            "The original stopped workspace is clean and its exact HEAD is integrated into the named local target commit. This advisory preview does not authorize removal."
        } else {
            "The original stopped workspace is clean and its exact HEAD is integrated into the named local target commit. Its ignored and settings files are listed and are removed with it. This advisory preview does not authorize removal."
        });
        Ok(())
    })();
    if let Err(error) = checked {
        admission = None;
        if let Some(Refusal(reason, _)) = error.downcast_ref::<Refusal>() {
            report["kind"] = json!("refused");
            report["reason"] = json!(reason);
        }
        report["message"] = json!(format!("{error:#}").chars().take(2048).collect::<String>());
    }
    Ok((crate::graph::bounded(report, 32 * 1024)?, admission))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn carried_administration_refuses_index_edits_and_new_operation_markers() {
        let directory = tempfile::tempdir().unwrap();
        let index = directory.path().join("index");
        fs::write(&index, b"original index").unwrap();
        let proof = AdministrativeProof {
            evidence: BTreeMap::from([(
                index.clone(),
                Some(stat(&fs::symlink_metadata(&index).unwrap())),
            )]),
            operation_directories: vec![directory.path().to_owned()],
            deadline: Instant::now() + Duration::from_secs(30),
        };
        proof.validate().unwrap();
        fs::write(directory.path().join("MERGE_HEAD"), b"new operation").unwrap();
        assert!(proof.validate().is_err());
        fs::remove_file(directory.path().join("MERGE_HEAD")).unwrap();
        proof.validate().unwrap();
        fs::write(&index, b"different index").unwrap();
        assert!(proof.validate().is_err());
    }

    #[test]
    fn carried_administration_refuses_new_configuration_sources() {
        let directory = tempfile::tempdir().unwrap();
        let config = directory.path().join("config.worktree");
        let proof = AdministrativeProof {
            evidence: BTreeMap::from([(config.clone(), None)]),
            operation_directories: vec![directory.path().to_owned()],
            deadline: Instant::now() + Duration::from_secs(30),
        };
        proof.validate().unwrap();
        fs::write(config, b"[filter]\n").unwrap();
        assert!(proof.validate().is_err());
    }

    const LONG_QUERY: &str = "WITH RECURSIVE many(x) AS (VALUES(0) UNION ALL \
        SELECT x+1 FROM many WHERE x<1000000000) SELECT sum(x) FROM many";

    #[test]
    fn sqlite_vm_deadline_interrupts_work_and_retains_the_connection() {
        let conn = Connection::open_in_memory().unwrap();
        let started = Instant::now();
        bound_sqlite_reads(&conn, started + Duration::from_millis(100)).unwrap();
        assert_eq!(
            conn.query_row("SELECT 7", [], |r| r.get::<_, i64>(0))
                .unwrap(),
            7
        );
        let error = conn
            .query_row(LONG_QUERY, [], |r| r.get::<_, i64>(0))
            .unwrap_err();
        assert_eq!(
            error.sqlite_error_code(),
            Some(rusqlite::ErrorCode::OperationInterrupted)
        );
        assert!(started.elapsed() < Duration::from_secs(2));
        assert!(conn.is_autocommit());
    }

    #[test]
    fn sqlite_vm_observes_the_actual_inspection_job_cancellation() {
        use std::sync::mpsc;
        let (ready_tx, ready_rx) = mpsc::channel();
        let (run_tx, run_rx) = mpsc::channel();
        let (result_tx, result_rx) = mpsc::channel();
        let job = crate::inspection::Job::spawn(move || {
            let conn = Connection::open_in_memory().unwrap();
            bound_sqlite_reads(&conn, Instant::now() + Duration::from_secs(30)).unwrap();
            ready_tx.send(()).unwrap();
            run_rx.recv().unwrap();
            let error = conn
                .query_row(LONG_QUERY, [], |r| r.get::<_, i64>(0))
                .unwrap_err();
            result_tx.send(error.sqlite_error_code()).unwrap();
        })
        .unwrap();
        ready_rx.recv_timeout(Duration::from_secs(2)).unwrap();
        job.cancel();
        run_tx.send(()).unwrap();
        assert_eq!(
            result_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
            Some(rusqlite::ErrorCode::OperationInterrupted)
        );
        job.finish();
    }
}
