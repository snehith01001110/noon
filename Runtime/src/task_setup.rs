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
/// Entries recorded for a workspace's brought-along files (PL13 reads them).
const MAX_RECORDED: usize = 4096;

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

/// What Git ignores in `root` (directories wholly ignored end in `/`).
fn ignored(root: &Path, extra: Option<&Path>) -> Result<Vec<Vec<u8>>> {
    let mut command = git(root);
    command.args([
        "ls-files",
        "-z",
        "--others",
        "--ignored",
        "--directory",
        "--no-empty-directory",
    ]);
    match extra {
        Some(patterns) => command.arg(format!("--exclude-from={}", patterns.display())),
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

/// The ignored entries of `root` that `patterns` name: Git matches the patterns
/// (gitignore rules), and only what the repository itself ignores is kept. A
/// pattern naming a folder that is only partly ignored brings its ignored parts.
pub fn matching(root: &Path, patterns: &[String]) -> Result<Vec<Vec<u8>>> {
    if patterns.is_empty() {
        return Ok(Vec::new());
    }
    for pattern in patterns {
        validate_pattern(pattern)?;
    }
    let file = tempfile::NamedTempFile::new()?;
    std::fs::write(file.path(), patterns.join("\n") + "\n")?;
    let wanted = ignored(root, Some(file.path()))?;
    let repository = ignored(root, None)?;
    let covered = |path: &[u8]| {
        repository.iter().any(|ignored| {
            ignored.as_slice() == path || (ignored.ends_with(b"/") && path.starts_with(ignored))
        })
    };
    let mut result: Vec<Vec<u8>> = Vec::new();
    for entry in wanted {
        if covered(&entry) {
            result.push(entry);
        } else if entry.ends_with(b"/") {
            // A folder only partly ignored: its ignored parts.
            result.extend(repository.iter().filter(|i| i.starts_with(&entry)).cloned());
        }
    }
    result.sort();
    result.dedup();
    // A folder already brought whole covers what lies under it.
    let folders: Vec<Vec<u8>> = result
        .iter()
        .filter(|p| p.ends_with(b"/"))
        .cloned()
        .collect();
    result.retain(|p| !folders.iter().any(|f| f != p && p.starts_with(f)));
    Ok(result)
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
    /// Each copied top entry `[path, kind, files, bytes, newest modification ns]`,
    /// for PL13's "unchanged since" (at most 4,096).
    pub entries: Vec<Value>,
    pub cloned: bool,
}

fn relative(bytes: &[u8]) -> Option<PathBuf> {
    let path = PathBuf::from(OsStr::from_bytes(bytes.strip_suffix(b"/").unwrap_or(bytes)));
    let safe = !path.as_os_str().is_empty()
        && path.components().all(|c| matches!(c, Component::Normal(_)));
    safe.then_some(path)
}

/// Every folder above `path` inside `root` is a real folder (not a link), so a
/// copy never reads through a link out of the project.
fn parents_are_folders(root: &Path, path: &Path) -> bool {
    let mut current = root.to_path_buf();
    let mut components: Vec<_> = path.components().collect();
    components.pop();
    for component in components {
        current.push(component);
        match std::fs::symlink_metadata(&current) {
            Ok(m) if m.file_type().is_dir() => {}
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
    // CLONE_NOFOLLOW: a link is cloned as a link; a folder is cloned whole.
    // <sys/clonefile.h>: CLONE_NOFOLLOW.
    const CLONE_NOFOLLOW: u32 = 0x0001;
    unsafe { libc::clonefile(source.as_ptr(), target.as_ptr(), CLONE_NOFOLLOW) == 0 }
}
#[cfg(not(target_os = "macos"))]
fn clone(_source: &Path, _target: &Path) -> bool {
    false
}

/// Copies `source` to `target` (which doesn't exist) without following links:
/// files' bytes, links as links, folders entry by entry.
fn plain_copy(source: &Path, target: &Path, totals: &mut (u64, u64)) -> Result<()> {
    let metadata = std::fs::symlink_metadata(source)?;
    let kind = metadata.file_type();
    if kind.is_symlink() {
        std::os::unix::fs::symlink(std::fs::read_link(source)?, target)?;
        totals.0 += 1;
    } else if kind.is_dir() {
        std::fs::create_dir(target)?;
        for entry in std::fs::read_dir(source)? {
            let entry = entry?;
            plain_copy(&entry.path(), &target.join(entry.file_name()), totals)?;
        }
        std::fs::set_permissions(target, metadata.permissions())?;
    } else if kind.is_file() {
        std::fs::copy(source, target)?;
        totals.0 += 1;
        totals.1 += metadata.len();
    }
    Ok(())
}

/// Files and bytes under `path` (links counted, not followed), and the newest
/// modification, for the record.
fn measure(path: &Path) -> (u64, u64, i128) {
    use std::os::unix::fs::MetadataExt;
    let Ok(metadata) = std::fs::symlink_metadata(path) else {
        return (0, 0, 0);
    };
    let newest = metadata.mtime() as i128 * 1_000_000_000 + metadata.mtime_nsec() as i128;
    if metadata.file_type().is_dir() {
        let mut totals = (0, 0, newest);
        for entry in std::fs::read_dir(path).into_iter().flatten().flatten() {
            let (files, bytes, inner) = measure(&entry.path());
            totals.0 += files;
            totals.1 += bytes;
            totals.2 = totals.2.max(inner);
        }
        totals
    } else {
        (
            1,
            if metadata.file_type().is_file() {
                metadata.len()
            } else {
                0
            },
            newest,
        )
    }
}

/// Copies the ignored files `patterns` name from `root` into `workspace`.
pub fn bring(root: &Path, workspace: &Path, patterns: &[String]) -> Result<Copied> {
    let mut copied = Copied::default();
    let entries = matching(root, patterns)?;
    for pattern in patterns {
        // Which patterns matched nothing, as Git sees each alone (best effort).
        let one = matching(root, std::slice::from_ref(pattern)).unwrap_or_default();
        if one.is_empty() {
            copied.unmatched.push(pattern.clone());
        }
    }
    let mut any_clone = false;
    for bytes in entries {
        let shown = String::from_utf8_lossy(&bytes).into_owned();
        let Some(path) = relative(&bytes) else {
            copied.kept.push(shown);
            continue;
        };
        let source = root.join(&path);
        let target = workspace.join(&path);
        if !parents_are_folders(root, &path) || std::fs::symlink_metadata(&source).is_err() {
            copied.kept.push(shown);
            continue;
        }
        if std::fs::symlink_metadata(&target).is_ok() {
            // The workspace's own (tracked) file or folder is never replaced; a
            // folder it has gets the ignored entries it lacks.
            if std::fs::symlink_metadata(&source).is_ok_and(|m| m.is_dir())
                && std::fs::symlink_metadata(&target).is_ok_and(|m| m.is_dir())
            {
                let mut inner = (0, 0);
                merge(&source, &target, &mut inner, &mut copied.kept, &path)?;
                copied.files += inner.0;
                copied.bytes += inner.1;
            } else {
                copied.kept.push(shown);
            }
            continue;
        }
        if let Some(parent) = target.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let mut totals = (0, 0);
        if clone(&source, &target) {
            any_clone = true;
            let (files, bytes, _) = measure(&target);
            totals = (files, bytes);
        } else {
            if std::fs::symlink_metadata(&target).is_ok() {
                // A failed clone may leave a partial folder: never mixed with a copy.
                bail!("Couldn't copy {shown}: a partial copy is in the workspace");
            }
            plain_copy(&source, &target, &mut totals)?;
        }
        copied.files += totals.0;
        copied.bytes += totals.1;
        if copied.entries.len() < MAX_RECORDED {
            let (files, bytes, newest) = measure(&target);
            let kind = if bytes_is_dir(&target) { "dir" } else { "file" };
            copied.entries.push(json!([
                path.to_string_lossy(),
                kind,
                files,
                bytes,
                newest.to_string()
            ]));
        }
    }
    copied.cloned = any_clone;
    Ok(copied)
}

fn bytes_is_dir(path: &Path) -> bool {
    std::fs::symlink_metadata(path).is_ok_and(|m| m.is_dir())
}

/// Copies what `source` has and `target` lacks, entry by entry, never replacing.
fn merge(
    source: &Path,
    target: &Path,
    totals: &mut (u64, u64),
    kept: &mut Vec<String>,
    shown: &Path,
) -> Result<()> {
    for entry in std::fs::read_dir(source)? {
        let entry = entry?;
        let from = entry.path();
        let to = target.join(entry.file_name());
        let name = shown.join(entry.file_name());
        match std::fs::symlink_metadata(&to) {
            Ok(existing) if existing.is_dir() && entry.file_type()?.is_dir() => {
                merge(&from, &to, totals, kept, &name)?
            }
            Ok(_) => kept.push(name.to_string_lossy().into_owned()),
            Err(_) => {
                if !clone(&from, &to) {
                    plain_copy(&from, &to, totals)?;
                } else {
                    let (files, bytes, _) = measure(&to);
                    totals.0 += files;
                    totals.1 += bytes;
                }
            }
        }
    }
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
    let root_ignored = ignored(root, None).unwrap_or_default();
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
        assert_eq!(copied.entries.len(), 3);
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
