//! PL3: a project's setup for new tasks: the ignored files every new workspace
//! gets ("Bring along") and a command to run in it ("Then run"), chosen once per
//! project by the user and kept in this runtime's data (`metadata`,
//! `task_setup:<project id>`), so a host's projects keep theirs.
//!
//! Copying (`bring`): only files Git ignores in the project's own folder that
//! match the user's gitignore-style patterns (Git itself matches them:
//! `ls-files --others --ignored`), never over a file the workspace has (its
//! tracked files), never from outside the project, links copied as links, names
//! as bytes. On APFS each entry is a clone (`clonefile`), else a plain copy.
//!
//! The command is the user's own, kept here. Noon never runs a command it found in
//! the repository (`.worktreeinclude` and `conductor.json` are only read for
//! suggestions, as patterns and text the user can choose to save).
use anyhow::{bail, Context, Result};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::ffi::OsStr;
use std::os::unix::ffi::OsStrExt;
use std::path::{Component, Path, PathBuf};
use std::process::Command;

pub const CAPABILITY: &str = "task_setup_v1";
/// The longest a setup command may run before it counts as failed.
pub const COMMAND_LIMIT: std::time::Duration = std::time::Duration::from_secs(600);
const MAX_PATTERNS: usize = 64;
const MAX_PATTERN_BYTES: usize = 256;
const MAX_COMMAND_BYTES: usize = 4096;

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Setup {
    /// Gitignore-style patterns of ignored files to copy.
    pub bring: Vec<String>,
    /// Run in the workspace after copying, before the agent; none when empty.
    pub command: Option<String>,
}

impl Setup {
    pub fn validate(&self) -> Result<()> {
        if self.bring.len() > MAX_PATTERNS {
            bail!("At most {MAX_PATTERNS} patterns to bring along");
        }
        for pattern in &self.bring {
            validate_pattern(pattern)?;
        }
        if let Some(command) = &self.command {
            if command.len() > MAX_COMMAND_BYTES || command.contains('\0') {
                bail!("The setup command must be at most {MAX_COMMAND_BYTES} bytes");
            }
        }
        Ok(())
    }
    pub fn is_empty(&self) -> bool {
        self.bring.is_empty() && self.command.as_deref().is_none_or(|c| c.trim().is_empty())
    }
}

/// A pattern names files inside the project: relative (no leading `/` or `~`),
/// no `..`, no NUL, no newline (Git reads patterns one a line).
pub fn validate_pattern(pattern: &str) -> Result<()> {
    let trimmed = pattern.trim_start_matches('!');
    if pattern.is_empty() || pattern.len() > MAX_PATTERN_BYTES {
        bail!("A pattern must be 1 to {MAX_PATTERN_BYTES} bytes");
    }
    if pattern.contains(['\0', '\n', '\r']) {
        bail!("A pattern can't hold a line break");
    }
    // Relative to the project's folder: an absolute path or a home folder is refused
    // (gitignore's leading `/` would read as one).
    if trimmed.starts_with('/') || trimmed.starts_with('~') || trimmed.starts_with('\\') {
        bail!("Patterns are relative to the project's folder: {pattern}");
    }
    if trimmed.split('/').any(|part| part == "..") {
        bail!("Patterns name files inside the project, never above it: {pattern}");
    }
    Ok(())
}

/// "1 file", "3 files".
pub fn plural(count: u64, noun: &str) -> String {
    format!("{count} {noun}{}", if count == 1 { "" } else { "s" })
}

fn key(project: &str) -> String {
    format!("task_setup:{project}")
}

pub fn load(db: &rusqlite::Connection, project: &str) -> Result<Option<Setup>> {
    let value: Option<String> = db
        .query_row(
            "SELECT value FROM metadata WHERE key=?1",
            [key(project)],
            |r| r.get(0),
        )
        .optional()?;
    // An unreadable record is treated as none, never an error that stops a start.
    Ok(value.and_then(|v| serde_json::from_str::<Setup>(&v).ok()))
}

pub fn save(db: &rusqlite::Connection, project: &str, setup: &Setup) -> Result<()> {
    setup.validate()?;
    if setup.is_empty() {
        db.execute("DELETE FROM metadata WHERE key=?1", [key(project)])?;
    } else {
        db.execute(
            "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            params![key(project), serde_json::to_string(setup)?],
        )?;
    }
    Ok(())
}

/// The Git the runtime runs, with the repository's hooks, fsmonitor and filters out
/// of the way (listing only).
fn git(root: &Path) -> Command {
    let mut command = Command::new(crate::platform::git());
    command
        .arg("-C")
        .arg(root)
        .args([
            "-c",
            "core.fsmonitor=false",
            "-c",
            "core.hooksPath=/dev/null",
        ])
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE");
    command
}

fn nul_paths(output: &[u8]) -> Vec<Vec<u8>> {
    output
        .split(|b| *b == 0)
        .filter(|p| !p.is_empty())
        .map(<[u8]>::to_vec)
        .collect()
}

/// What Git lists as untracked and ignored in `root`: by the repository's own rules,
/// or (`patterns`) by those patterns alone. With `directory`, a folder wholly so is
/// one entry ending in `/`; without, every file is listed.
fn ignored(root: &Path, patterns: Option<&Path>, directory: bool) -> Result<Vec<Vec<u8>>> {
    let mut command = git(root);
    command.args(["ls-files", "-z", "--others", "--ignored"]);
    if directory {
        command.args(["--directory", "--no-empty-directory"]);
    }
    match patterns {
        Some(file) => command.arg(format!("--exclude-from={}", file.display())),
        None => command.arg("--exclude-standard"),
    };
    let output = command
        .output()
        .context("Git couldn't list the project's ignored files")?;
    if !output.status.success() {
        bail!(
            "Git couldn't list the project's ignored files: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }
    Ok(nul_paths(&output.stdout))
}

/// Which of `paths` (relative, a folder ending in `/`) the repository's own rules
/// ignore (`git check-ignore`; a tracked path never is).
fn repository_ignores(
    root: &Path,
    paths: &[Vec<u8>],
) -> Result<std::collections::HashSet<Vec<u8>>> {
    use std::io::Write as _;
    if paths.is_empty() {
        return Ok(Default::default());
    }
    let mut child = git(root)
        .args(["check-ignore", "-z", "--stdin"])
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .spawn()
        .context("Git couldn't check the project's ignored files")?;
    let mut input = child.stdin.take().unwrap();
    let list: Vec<u8> = paths
        .iter()
        .flat_map(|p| p.iter().copied().chain([0]))
        .collect();
    let writer = std::thread::spawn(move || input.write_all(&list));
    let output = child.wait_with_output()?;
    let _ = writer.join();
    // 0: some ignored, 1: none; anything else is an error.
    if !matches!(output.status.code(), Some(0 | 1)) {
        bail!("Git couldn't check the project's ignored files");
    }
    Ok(nul_paths(&output.stdout).into_iter().collect())
}

/// The ignored entries of `root` that `patterns` name: Git matches the patterns
/// (gitignore rules) and keeps only what the repository itself ignores. A folder
/// the patterns name whole and the repository ignores whole is one entry (`dir/`,
/// cloned whole); otherwise each file is its own entry, so a file inside a folder
/// that is only partly ignored, or named by a file pattern, still arrives.
pub fn matching(root: &Path, patterns: &[String]) -> Result<Vec<Vec<u8>>> {
    if patterns.is_empty() {
        return Ok(Vec::new());
    }
    for pattern in patterns {
        validate_pattern(pattern)?;
    }
    let mut file = crate::scratch::NamedFile::new()?;
    std::io::Write::write_all(file.file(), (patterns.join("\n") + "\n").as_bytes())?;
    let wanted_folders: Vec<Vec<u8>> = ignored(root, Some(file.path()), true)?
        .into_iter()
        .filter(|p| p.ends_with(b"/"))
        .collect();
    // Whole only where the repository's own listing has the folder (or one above
    // it) wholly ignored: `check-ignore` calls `dir/` ignored under `dir/*` even
    // when `!dir/keep` keeps a file in it, which a whole copy would bring.
    let wholly: Vec<Vec<u8>> = ignored(root, None, true)?
        .into_iter()
        .filter(|p| p.ends_with(b"/"))
        .collect();
    let mut folders: Vec<Vec<u8>> = wanted_folders
        .into_iter()
        .filter(|f| wholly.iter().any(|w| f.starts_with(w)))
        .collect();
    folders.sort();
    // An inner folder under one already taken whole adds nothing.
    let taken: Vec<Vec<u8>> = folders.clone();
    folders.retain(|f| !taken.iter().any(|t| t != f && f.starts_with(t)));
    let files: Vec<Vec<u8>> = ignored(root, Some(file.path()), false)?
        .into_iter()
        .filter(|p| !folders.iter().any(|f| p.starts_with(f)))
        .collect();
    let ignored_files = repository_ignores(root, &files)?;
    let mut result = folders;
    result.extend(files.into_iter().filter(|f| ignored_files.contains(f)));
    result.sort();
    result.dedup();
    Ok(result)
}

/// Whether one pattern names anything untracked: the first entry Git lists is
/// enough (it is stopped there).
fn names_anything(root: &Path, pattern: &str) -> bool {
    use std::io::Read as _;
    let Ok(mut file) = crate::scratch::NamedFile::new() else {
        return true;
    };
    if std::io::Write::write_all(file.file(), format!("{pattern}\n").as_bytes()).is_err() {
        return true;
    }
    let mut command = git(root);
    command
        .args(["ls-files", "-z", "--others", "--ignored"])
        .arg(format!("--exclude-from={}", file.path().display()))
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null());
    let Ok(mut child) = command.spawn() else {
        return true;
    };
    let mut first = [0u8; 1];
    let found = child
        .stdout
        .take()
        .is_some_and(|mut out| out.read(&mut first).is_ok_and(|n| n > 0));
    let _ = child.kill();
    let _ = child.wait();
    found
}

/// What one setup copied.
#[derive(Debug, Default, Serialize)]
pub struct Copied {
    pub files: u64,
    pub bytes: u64,
    /// Kept: the workspace already has it (a tracked file), or it isn't safe to copy.
    pub kept: Vec<String>,
    /// Patterns that matched nothing.
    pub unmatched: Vec<String>,
    /// Each copied file and link `[path, kind, size, inode, change time ns]`, for
    /// PL13's check that a brought-along file is unchanged: any write, a mode or
    /// time change (`cp -p`, `touch`) and a replacement each change the change
    /// time or the inode, which no tool can set back.
    #[serde(skip)]
    pub record: Vec<Value>,
    pub cloned: bool,
}

/// Stopped while copying (Stop, or the supervisor's pipe closed).
#[derive(Debug)]
pub struct Stopped;
impl std::fmt::Display for Stopped {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("stopped")
    }
}
impl std::error::Error for Stopped {}

fn relative(bytes: &[u8]) -> Option<PathBuf> {
    let path = PathBuf::from(OsStr::from_bytes(bytes.strip_suffix(b"/").unwrap_or(bytes)));
    let safe = !path.as_os_str().is_empty()
        && path.components().all(|c| matches!(c, Component::Normal(_)));
    safe.then_some(path)
}

/// Every folder above `path` under `base` is a real folder (not a link), so a copy
/// never reads or writes through a link out of the project or the workspace.
fn parents_are_folders(base: &Path, path: &Path) -> bool {
    let mut current = base.to_path_buf();
    let mut components: Vec<_> = path.components().collect();
    components.pop();
    for component in components {
        current.push(component);
        match std::fs::symlink_metadata(&current) {
            Ok(m) if m.file_type().is_dir() => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return true,
            _ => return false,
        }
    }
    true
}

#[cfg(target_os = "macos")]
fn clone(source: &Path, target: &Path) -> bool {
    use std::ffi::CString;
    let (Ok(source), Ok(target)) = (
        CString::new(source.as_os_str().as_bytes()),
        CString::new(target.as_os_str().as_bytes()),
    ) else {
        return false;
    };
    // <sys/clonefile.h>: CLONE_NOFOLLOW (a link is cloned as a link; a folder whole).
    const CLONE_NOFOLLOW: u32 = 0x0001;
    unsafe { libc::clonefile(source.as_ptr(), target.as_ptr(), CLONE_NOFOLLOW) == 0 }
}
#[cfg(not(target_os = "macos"))]
fn clone(_source: &Path, _target: &Path) -> bool {
    false
}

/// Copies `source` to `target` (which doesn't exist) without following links:
/// files' bytes, links as links, folders entry by entry; `stop` is asked at each.
fn plain_copy(source: &Path, target: &Path, stop: &dyn Fn() -> bool) -> Result<()> {
    if stop() {
        return Err(Stopped.into());
    }
    let metadata = std::fs::symlink_metadata(source)?;
    let kind = metadata.file_type();
    if kind.is_symlink() {
        std::os::unix::fs::symlink(std::fs::read_link(source)?, target)?;
    } else if kind.is_dir() {
        std::fs::create_dir(target)?;
        for entry in std::fs::read_dir(source)? {
            let entry = entry?;
            plain_copy(&entry.path(), &target.join(entry.file_name()), stop)?;
        }
        std::fs::set_permissions(target, metadata.permissions())?;
    } else if kind.is_file() {
        std::fs::copy(source, target)?;
    }
    Ok(())
}

/// A copy of `source` at `target` (which doesn't exist), whole or not at all: made
/// beside it under a temporary name, a clone where the file system can, and moved
/// into place in one step once complete. A failure removes the partial copy
/// (made here, never the user's).
fn copy_whole(source: &Path, target: &Path, stop: &dyn Fn() -> bool) -> Result<bool> {
    let parent = target.parent().context("no folder")?;
    let name = target.file_name().context("no name")?.to_string_lossy();
    let staging = parent.join(format!(
        ".{name}.noon-copy-{}",
        crate::ids::Uuid::new_v4().simple()
    ));
    let cloned = clone(source, &staging);
    let result = if cloned {
        Ok(())
    } else {
        plain_copy(source, &staging, stop)
    };
    let result = result.and_then(|_| {
        if stop() {
            return Err(Stopped.into());
        }
        // Never over something that appeared meanwhile.
        if std::fs::symlink_metadata(target).is_ok() {
            bail!("{} appeared in the workspace meanwhile", target.display());
        }
        std::fs::rename(&staging, target)?;
        Ok(())
    });
    if let Err(error) = result {
        if std::fs::symlink_metadata(&staging).is_ok_and(|m| m.is_dir()) {
            let _ = std::fs::remove_dir_all(&staging);
        } else {
            let _ = std::fs::remove_file(&staging);
        }
        return Err(error);
    }
    Ok(cloned)
}

/// Each file and link under `path` (`shown` its path in the workspace), recorded.
fn record(path: &Path, shown: &Path, copied: &mut Copied) {
    use std::os::unix::fs::MetadataExt;
    let Ok(metadata) = std::fs::symlink_metadata(path) else {
        return;
    };
    let kind = metadata.file_type();
    if kind.is_dir() {
        for entry in std::fs::read_dir(path).into_iter().flatten().flatten() {
            record(&entry.path(), &shown.join(entry.file_name()), copied);
        }
        return;
    }
    copied.files += 1;
    if kind.is_file() {
        copied.bytes += metadata.len();
    }
    let changed = metadata.ctime() as i128 * 1_000_000_000 + metadata.ctime_nsec() as i128;
    copied.record.push(json!([
        shown.to_string_lossy(),
        if kind.is_symlink() { "link" } else { "file" },
        metadata.len(),
        metadata.ino(),
        changed.to_string()
    ]));
}

/// Copies the ignored files `patterns` name from `root` into `workspace`, asking
/// `stop` between every entry and file.
pub fn bring(
    root: &Path,
    workspace: &Path,
    patterns: &[String],
    stop: &dyn Fn() -> bool,
) -> Result<Copied> {
    let mut copied = Copied::default();
    let entries = matching(root, patterns)?;
    for pattern in patterns {
        if !pattern.starts_with('!') && !names_anything(root, pattern) {
            copied.unmatched.push(pattern.clone());
        }
    }
    for bytes in entries {
        if stop() {
            return Err(Stopped.into());
        }
        let shown = String::from_utf8_lossy(&bytes).into_owned();
        let Some(path) = relative(&bytes) else {
            copied.kept.push(shown);
            continue;
        };
        let source = root.join(&path);
        let target = workspace.join(&path);
        if !parents_are_folders(root, &path)
            || !parents_are_folders(workspace, &path)
            || std::fs::symlink_metadata(&source).is_err()
        {
            copied.kept.push(shown);
            continue;
        }
        if std::fs::symlink_metadata(&target).is_ok() {
            // The workspace's own (tracked) file or folder is never replaced; a
            // folder it has gets the ignored entries it lacks, each whole.
            if std::fs::symlink_metadata(&source).is_ok_and(|m| m.is_dir())
                && std::fs::symlink_metadata(&target).is_ok_and(|m| m.is_dir())
            {
                merge(&source, &target, &path, &mut copied, stop)?;
            } else {
                copied.kept.push(shown);
            }
            continue;
        }
        if let Some(parent) = target.parent() {
            std::fs::create_dir_all(parent)?;
        }
        if copy_whole(&source, &target, stop)? {
            copied.cloned = true;
        }
        record(&target, &path, &mut copied);
    }
    Ok(copied)
}

/// Copies what `source` has and `target` lacks, entry by entry, each whole, never
/// replacing.
fn merge(
    source: &Path,
    target: &Path,
    shown: &Path,
    copied: &mut Copied,
    stop: &dyn Fn() -> bool,
) -> Result<()> {
    for entry in std::fs::read_dir(source)? {
        if stop() {
            return Err(Stopped.into());
        }
        let entry = entry?;
        let from = entry.path();
        let to = target.join(entry.file_name());
        let name = shown.join(entry.file_name());
        match std::fs::symlink_metadata(&to) {
            Ok(existing) if existing.is_dir() && entry.file_type()?.is_dir() => {
                merge(&from, &to, &name, copied, stop)?
            }
            Ok(_) => copied.kept.push(name.to_string_lossy().into_owned()),
            Err(_) => {
                if copy_whole(&from, &to, stop)? {
                    copied.cloned = true;
                }
                record(&to, &name, copied);
            }
        }
    }
    Ok(())
}

/// Where a workspace's record of what it got is kept, in Noon's data: one JSON
/// array per task or copy, written whole (PL13 reads it).
pub fn record_path(data: &Path, session: &str) -> PathBuf {
    data.join("task-setup").join(format!("{session}.json"))
}

/// Writes `copied`'s record for `session` (adding to what an earlier try copied).
pub fn save_record(data: &Path, session: &str, copied: &Copied) -> Result<()> {
    if crate::ids::Uuid::parse_str(session).is_err() {
        bail!("not a task");
    }
    let path = record_path(data, session);
    std::fs::create_dir_all(path.parent().unwrap())?;
    let mut all: Vec<Value> = std::fs::read(&path)
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default();
    all.extend(copied.record.iter().cloned());
    let mut temporary = crate::scratch::NamedFile::new_in(path.parent().unwrap())?;
    std::io::Write::write_all(temporary.file(), &serde_json::to_vec(&all)?)?;
    temporary.persist(&path)?;
    Ok(())
}

/// What `project.task_setup.get` suggests: ignored files at the project's root
/// that look like local settings (`.env`, `.env.*`, not the examples), what a
/// `.worktreeinclude` lists, dependency folders unticked with the reason (never
/// `.venv`), and commands from the lock files found or a `conductor.json`.
pub fn suggestions(root: &Path) -> Value {
    let mut bring: Vec<Value> = Vec::new();
    let mut seen = std::collections::BTreeSet::new();
    let mut add = |pattern: String, ticked: bool, reason: &str| {
        if validate_pattern(&pattern).is_ok() && seen.insert(pattern.clone()) {
            bring.push(json!({"pattern": pattern, "ticked": ticked, "reason": reason}));
        }
    };
    let root_ignored = ignored(root, None, true).unwrap_or_default();
    for entry in &root_ignored {
        let name = String::from_utf8_lossy(entry).into_owned();
        if name.contains('/') && !name.ends_with('/') || name.matches('/').count() > 1 {
            continue;
        }
        let bare = name.trim_end_matches('/');
        let example = [".example", ".sample", ".template", ".dist"]
            .iter()
            .any(|s| bare.ends_with(s));
        if (bare == ".env" || bare.starts_with(".env.")) && !example {
            add(bare.to_owned(), true, "Local settings Git ignores");
        }
        if bare == "node_modules" {
            add(
                "node_modules/".into(),
                false,
                "A copied node_modules usually works, but your setup command can install it fresh",
            );
        }
    }
    if let Ok(text) = std::fs::read_to_string(root.join(".worktreeinclude")) {
        for line in text
            .lines()
            .map(str::trim)
            .filter(|l| !l.is_empty() && !l.starts_with('#'))
        {
            if !line.trim_end_matches('/').ends_with(".venv") {
                add(line.to_owned(), true, "Listed in .worktreeinclude");
            }
        }
    }
    let mut commands: Vec<Value> = Vec::new();
    let locks = [
        ("pnpm-lock.yaml", "pnpm install --frozen-lockfile"),
        ("package-lock.json", "npm ci"),
        ("yarn.lock", "yarn install --immutable"),
        ("bun.lockb", "bun install"),
        ("bun.lock", "bun install"),
        ("uv.lock", "uv sync"),
        ("Gemfile.lock", "bundle install"),
        ("go.sum", "go mod download"),
        ("Cargo.lock", "cargo fetch"),
    ];
    for (file, command) in locks {
        if root.join(file).is_file() && !commands.iter().any(|c| c["command"] == command) {
            commands.push(json!({"command": command, "reason": format!("{file} is here")}));
        }
    }
    if let Ok(text) = std::fs::read_to_string(root.join("conductor.json")) {
        if let Some(script) = serde_json::from_str::<Value>(&text)
            .ok()
            .and_then(|v| v["scripts"]["setup"].as_str().map(str::to_owned))
            .filter(|s| !s.trim().is_empty() && s.len() <= MAX_COMMAND_BYTES)
        {
            commands.push(json!({"command": script, "reason": "conductor.json's setup script"}));
        }
    }
    json!({"bring": bring, "commands": commands})
}

#[cfg(test)]
mod tests {
    use super::*;

    fn repo() -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        let run = |args: &[&str]| {
            assert!(Command::new("git")
                .arg("-C")
                .arg(dir.path())
                .args(args)
                .output()
                .unwrap()
                .status
                .success());
        };
        run(&["init", "-q", "-b", "main"]);
        std::fs::write(
            dir.path().join(".gitignore"),
            ".env*\n!.env.example\nnode_modules/\nlogs/*.log\n",
        )
        .unwrap();
        std::fs::write(dir.path().join(".env.example"), "A=\n").unwrap();
        std::fs::write(dir.path().join("README"), "x\n").unwrap();
        run(&["add", "."]);
        run(&[
            "-c",
            "user.email=t@e.invalid",
            "-c",
            "user.name=t",
            "commit",
            "-qm",
            "x",
        ]);
        dir
    }

    #[test]
    fn patterns_stay_inside_the_project() {
        for bad in [
            "../secret",
            "a/../../b",
            "~/x",
            "a\nb",
            "",
            "/etc/passwd",
            "/.env",
        ] {
            assert!(validate_pattern(bad).is_err(), "{bad:?}");
        }
        for good in [
            ".env",
            ".env.local",
            "config/*.json",
            "node_modules/",
            "!.env.example",
        ] {
            assert!(validate_pattern(good).is_ok(), "{good:?}");
        }
        assert!(Setup {
            bring: vec!["x".into(); 65],
            command: None
        }
        .validate()
        .is_err());
    }

    #[test]
    fn only_ignored_files_the_patterns_name_are_brought_and_tracked_ones_never_replaced() {
        let project = repo();
        let root = project.path();
        std::fs::write(root.join(".env"), "SECRET=1\n").unwrap();
        std::fs::write(root.join(".env.local"), "L=1\n").unwrap();
        std::fs::create_dir_all(root.join("node_modules/pkg")).unwrap();
        std::fs::write(root.join("node_modules/pkg/index.js"), "x").unwrap();
        std::fs::write(root.join("untracked.txt"), "not ignored").unwrap();
        let workspace = tempfile::tempdir().unwrap();
        // The workspace's own (tracked) README is never replaced.
        std::fs::write(workspace.path().join("README"), "tracked\n").unwrap();
        let copied = bring(
            root,
            workspace.path(),
            &[
                ".env*".into(),
                "untracked.txt".into(),
                "README".into(),
                "node_modules/".into(),
                "missing.*".into(),
            ],
            &|| false,
        )
        .unwrap();
        assert_eq!(
            std::fs::read_to_string(workspace.path().join(".env")).unwrap(),
            "SECRET=1\n"
        );
        assert!(workspace.path().join(".env.local").exists());
        assert!(workspace.path().join("node_modules/pkg/index.js").exists());
        assert!(
            !workspace.path().join("untracked.txt").exists(),
            "not ignored: never brought"
        );
        assert!(
            !workspace.path().join(".env.example").exists(),
            "tracked: never brought"
        );
        assert_eq!(
            std::fs::read_to_string(workspace.path().join("README")).unwrap(),
            "tracked\n"
        );
        assert!(copied.unmatched.contains(&"missing.*".to_string()));
        assert_eq!(copied.files, 3);
        let recorded: Vec<&str> = copied
            .record
            .iter()
            .map(|r| r[0].as_str().unwrap())
            .collect();
        assert_eq!(recorded.len(), 3);
        assert!(
            recorded.contains(&"node_modules/pkg/index.js"),
            "{recorded:?}"
        );
        // No temporary copy is left behind.
        assert!(!std::fs::read_dir(workspace.path())
            .unwrap()
            .flatten()
            .any(|e| e.file_name().to_string_lossy().contains("noon-copy")));
    }

    #[test]
    fn a_file_pattern_inside_an_ignored_or_partly_ignored_folder_still_arrives() {
        let project = repo();
        let root = project.path();
        std::fs::write(root.join(".gitignore"), "cfg/\nlogs/*.log\n").unwrap();
        std::fs::create_dir_all(root.join("cfg")).unwrap();
        std::fs::write(root.join("cfg/settings.json"), "{}").unwrap();
        std::fs::write(root.join("cfg/other.txt"), "x").unwrap();
        std::fs::create_dir_all(root.join("logs")).unwrap();
        std::fs::write(root.join("logs/a.log"), "log").unwrap();
        std::fs::write(root.join("logs/notes.txt"), "not ignored").unwrap();
        let workspace = tempfile::tempdir().unwrap();
        let copied = bring(
            root,
            workspace.path(),
            &["cfg/settings.json".into(), "logs/".into()],
            &|| false,
        )
        .unwrap();
        assert!(workspace.path().join("cfg/settings.json").exists());
        assert!(!workspace.path().join("cfg/other.txt").exists());
        assert!(
            workspace.path().join("logs/a.log").exists(),
            "the ignored file of a partly ignored folder"
        );
        assert!(
            !workspace.path().join("logs/notes.txt").exists(),
            "never what the repository doesn't ignore"
        );
        assert!(copied.unmatched.is_empty(), "{:?}", copied.unmatched);
    }

    #[test]
    fn a_folder_whose_rules_keep_a_file_is_copied_file_by_file() {
        let project = repo();
        let root = project.path();
        std::fs::write(root.join(".gitignore"), "mix/*\n!mix/keep.txt\n").unwrap();
        std::fs::create_dir_all(root.join("mix")).unwrap();
        std::fs::write(root.join("mix/o"), "ignored").unwrap();
        std::fs::write(root.join("mix/keep.txt"), "not ignored").unwrap();
        let workspace = tempfile::tempdir().unwrap();
        bring(root, workspace.path(), &["mix/".into()], &|| false).unwrap();
        assert!(workspace.path().join("mix/o").exists());
        assert!(
            !workspace.path().join("mix/keep.txt").exists(),
            "a file the repository doesn't ignore was brought"
        );
    }

    #[test]
    fn a_stop_leaves_no_partial_copy() {
        let project = repo();
        let root = project.path();
        std::fs::create_dir_all(root.join("node_modules/pkg")).unwrap();
        for n in 0..50 {
            std::fs::write(root.join(format!("node_modules/pkg/{n}.js")), "x").unwrap();
        }
        std::fs::write(root.join(".env"), "S=1").unwrap();
        let workspace = tempfile::tempdir().unwrap();
        let asked = std::cell::Cell::new(0);
        let stop = || {
            asked.set(asked.get() + 1);
            asked.get() > 2
        };
        let error = bring(
            root,
            workspace.path(),
            &[".env".into(), "node_modules/".into()],
            &stop,
        )
        .unwrap_err();
        assert!(error.downcast_ref::<Stopped>().is_some());
        let left: Vec<String> = std::fs::read_dir(workspace.path())
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert!(left.iter().all(|name| name == ".env"), "{left:?}");
    }

    #[test]
    fn suggestions_name_local_settings_dependencies_and_lock_files_but_never_venv() {
        let project = repo();
        let root = project.path();
        std::fs::write(root.join(".env"), "S=1\n").unwrap();
        std::fs::create_dir(root.join("node_modules")).unwrap();
        std::fs::write(root.join("node_modules/x"), "").unwrap();
        std::fs::write(
            root.join(".worktreeinclude"),
            "# c\n.venv/\nconfig/local.json\n",
        )
        .unwrap();
        std::fs::write(root.join("package-lock.json"), "{}").unwrap();
        std::fs::write(
            root.join("conductor.json"),
            r#"{"scripts":{"setup":"make setup"}}"#,
        )
        .unwrap();
        let s = suggestions(root);
        let patterns: Vec<_> = s["bring"]
            .as_array()
            .unwrap()
            .iter()
            .map(|b| {
                (
                    b["pattern"].as_str().unwrap().to_owned(),
                    b["ticked"].as_bool().unwrap(),
                )
            })
            .collect();
        assert!(patterns.contains(&(".env".into(), true)), "{patterns:?}");
        assert!(patterns.contains(&("node_modules/".into(), false)));
        assert!(patterns.contains(&("config/local.json".into(), true)));
        assert!(!patterns.iter().any(|(p, _)| p.contains(".venv")));
        let commands: Vec<_> = s["commands"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| c["command"].as_str().unwrap().to_owned())
            .collect();
        assert_eq!(
            commands,
            vec!["npm ci".to_string(), "make setup".to_string()]
        );
    }
}
