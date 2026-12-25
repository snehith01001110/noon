//! FD1–FD2: a folder of code becomes a project. `project.inspect` says what a
//! folder is (a repository, a repository with no commits, a plain folder, or
//! one Noon refuses) and what setting up version control in it would do;
//! `project.setup` (`job.rs`) does it: `git init`, an optional `.gitignore`,
//! `add -A` and the first commit, then the project enters as `project.add`
//! makes it. Nothing here reads through `GitReader`: there may be no
//! repository yet. Nothing here follows a symbolic link inside the folder.
pub mod job;
pub mod journal;

use serde_json::{json, Value};
use std::{
    ffi::OsString,
    os::unix::ffi::{OsStrExt, OsStringExt},
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::atomic::AtomicBool,
    time::{Duration, Instant},
};

pub const CAPABILITY: &str = "project_setup_v1";
/// The most entries a folder may hold (the map's ceiling); the walk stops
/// counting there.
pub const ENTRY_CEILING: u64 = 1_000_000;
/// How long the walk may count.
const WALK_BUDGET: Duration = Duration::from_secs(10);
/// Past either, the first commit takes a while (`large`); past the entries,
/// the map draws only part of the folder (`very_large`).
const LARGE_ENTRIES: u64 = 250_000;
const LARGE_BYTES: u64 = 2 << 30;
/// The branch a plain folder's repository starts on.
const BRANCH: &str = "main";

/// Folders Noon proposes to leave out wherever they are, by name.
const HEAVY: [&str; 17] = [
    "node_modules",
    ".venv",
    "venv",
    "__pycache__",
    ".tox",
    ".next",
    ".nuxt",
    ".svelte-kit",
    ".turbo",
    ".parcel-cache",
    "coverage",
    "DerivedData",
    "Pods",
    ".gradle",
    ".dart_tool",
    ".pub-cache",
    ".terraform",
];
/// The most repositories inside the folder the plan lists.
const NESTED_LISTED: usize = 200;
/// `build` and `dist` are heavy only beside one of these.
const BUILD_MANIFESTS: [&str; 5] = [
    "package.json",
    "build.gradle",
    "build.gradle.kts",
    "pom.xml",
    "CMakeLists.txt",
];
/// Finder's files, proposed as a pattern (one line, any depth).
pub const DS_STORE: &str = ".DS_Store";

/// Whether a folder named `name` inside `parent` (whose own name is
/// `parent_name`) is one Noon proposes to leave out.
fn heavy_folder(name: &[u8], parent: &Path, parent_name: Option<&[u8]>) -> bool {
    let beside = |file: &str| std::fs::symlink_metadata(parent.join(file)).is_ok();
    match name {
        b"target" => beside("Cargo.toml"),
        b"build" | b"dist" => BUILD_MANIFESTS.iter().any(|m| beside(m)),
        b"bundle" => parent_name == Some(b"vendor"),
        _ => HEAVY.iter().any(|h| h.as_bytes() == name),
    }
}

/// A heavy folder (or, `pattern`, every `.DS_Store`) and what it holds.
#[derive(Clone, Debug, PartialEq)]
pub struct Heavy {
    pub path: String,
    pub entries: u64,
    pub bytes: u64,
    pub pattern: bool,
}

/// A Git repository inside the folder. `git add -A` records it as a link to its
/// commit, so its files aren't in the project's repository nor in a task's workspace.
#[derive(Clone, Debug, PartialEq)]
pub struct Nested {
    pub path: String,
    /// The heavy folder it is in, which the setup may leave out whole.
    pub inside: Option<String>,
    /// Without one, `git add -A` fails.
    pub commits: bool,
}

/// What the walk counted. `stopped` is `ceiling` or `deadline` when it
/// stopped early (`truncated`).
#[derive(Debug, Default)]
pub struct Walk {
    pub entries: u64,
    pub bytes: u64,
    pub stopped: Option<&'static str>,
    pub heavy: Vec<Heavy>,
    /// Not those inside another one.
    pub nested: Vec<Nested>,
}

/// Counts the folder's entries and bytes (a file's length; folders and links
/// count as entries of no size) and finds the heavy folders and the repositories
/// inside, without following
/// a symbolic link and without entering any `.git`. Stops at `ceiling` entries
/// or at `deadline`. A subfolder it can't read is skipped.
pub fn walk(root: &Path, deadline: Instant, ceiling: u64) -> Walk {
    let mut walk = Walk::default();
    let mut finder: Option<usize> = None;
    let mut seen: u64 = 0;
    // (folder, its path relative to the root, the heavy folder it is in)
    let mut stack: Vec<(PathBuf, Vec<u8>, Option<usize>)> =
        vec![(root.to_path_buf(), vec![], None)];
    while let Some((dir, rel, owner)) = stack.pop() {
        let Ok(read) = std::fs::read_dir(&dir) else {
            continue;
        };
        let parent_name =
            (!rel.is_empty()).then(|| rel.rsplit(|b| *b == b'/').next().unwrap_or(&[]));
        for entry in read.flatten() {
            seen += 1;
            if seen.is_multiple_of(1024) && Instant::now() >= deadline {
                walk.stopped = Some("deadline");
                return walk;
            }
            if walk.entries >= ceiling {
                walk.stopped = Some("ceiling");
                return walk;
            }
            let name = entry.file_name();
            let name = name.as_bytes();
            if name == b".git" {
                if let (false, Some(git)) = (rel.is_empty(), git_folder(&entry.path())) {
                    walk.nested.push(Nested {
                        path: String::from_utf8_lossy(&rel).into_owned(),
                        inside: owner.map(|index| walk.heavy[index].path.clone()),
                        commits: has_commits(&git),
                    });
                }
                continue;
            }
            // `DirEntry::metadata` doesn't follow a link (lstat).
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            walk.entries += 1;
            let size = if meta.is_file() { meta.len() } else { 0 };
            walk.bytes += size;
            if let Some(index) = owner {
                walk.heavy[index].entries += 1;
                walk.heavy[index].bytes += size;
            }
            let mut child = rel.clone();
            if !child.is_empty() {
                child.push(b'/');
            }
            child.extend_from_slice(name);
            if meta.is_dir() {
                let mut inner = owner;
                if owner.is_none() && heavy_folder(name, &dir, parent_name) {
                    walk.heavy.push(Heavy {
                        path: String::from_utf8_lossy(&child).into_owned(),
                        entries: 0,
                        bytes: 0,
                        pattern: false,
                    });
                    inner = Some(walk.heavy.len() - 1);
                }
                stack.push((entry.path(), child, inner));
            } else if owner.is_none() && name == DS_STORE.as_bytes() {
                let index = *finder.get_or_insert_with(|| {
                    walk.heavy.push(Heavy {
                        path: DS_STORE.into(),
                        entries: 0,
                        bytes: 0,
                        pattern: true,
                    });
                    walk.heavy.len() - 1
                });
                walk.heavy[index].entries += 1;
                walk.heavy[index].bytes += size;
            }
        }
    }
    walk
}

/// The Git folder a `.git` stands for, by Git's own rule: itself, or where the file a
/// submodule or a worktree has leads. Git takes any other for ordinary files, such as
/// a submodule's once the repository around it lost its `.git`.
fn git_folder(git: &Path) -> Option<PathBuf> {
    let meta = std::fs::metadata(git).ok()?;
    let folder = if meta.is_file() && meta.len() < 65536 {
        let text = std::fs::read(git).ok()?;
        let target = text.strip_prefix(b"gitdir: ")?.trim_ascii_end();
        git.parent()?.join(std::ffi::OsStr::from_bytes(target))
    } else {
        git.to_path_buf()
    };
    let whole = |at: &Path| at.join("objects").is_dir() && at.join("refs").is_dir();
    (std::fs::symlink_metadata(folder.join("HEAD")).is_ok() && whole(&common(&folder)))
        .then_some(folder)
}

/// A worktree's Git folder names the one that holds its objects and branches.
fn common(folder: &Path) -> PathBuf {
    match small(&folder.join("commondir")) {
        Some(text) => folder.join(text.trim()),
        None => folder.to_path_buf(),
    }
}

fn small(file: &Path) -> Option<String> {
    let meta = std::fs::metadata(file).ok()?;
    (meta.is_file() && meta.len() < 65536)
        .then(|| std::fs::read_to_string(file).ok())
        .flatten()
}

/// Whether a repository's HEAD is a commit: Git can't add one without. Read, not asked
/// of Git; what can't be read here (reftable) counts as having one.
fn has_commits(folder: &Path) -> bool {
    let common = common(folder);
    let Some(head) = small(&folder.join("HEAD")) else {
        return true;
    };
    let Some(name) = head.strip_prefix("ref: ").map(str::trim) else {
        return true;
    };
    common.join("reftable").exists()
        || common.join(name).is_file()
        || std::fs::read(common.join("packed-refs")).is_ok_and(|refs| {
            refs.split(|b| *b == b'\n')
                .any(|line| line.ends_with(format!(" {name}").as_bytes()))
        })
}

/// `nested` sorted, without those inside another one: that one's link stands for all.
fn outermost(mut nested: Vec<Nested>) -> Vec<Nested> {
    nested.sort_by(|a, b| a.path.split('/').cmp(b.path.split('/')));
    nested.dedup_by(|inner, outer| {
        inner
            .path
            .strip_prefix(&outer.path)
            .is_some_and(|rest| rest.starts_with('/'))
    });
    nested
}

/// What a folder is.
#[derive(Debug)]
pub enum Kind {
    /// Git with a commit: its root (the folder itself or one holding it).
    Repository(PathBuf),
    /// Git with no commit: its root and the branch HEAD names.
    Unborn { root: PathBuf, branch: String },
    /// No Git up the tree.
    Folder,
    /// A reason (PROTOCOL.md) and what it concerns.
    Refused(&'static str, String),
    /// `tools.check`'s reason.
    GitUnavailable(String),
}

/// What setting up version control would do.
#[derive(Debug)]
pub struct Plan {
    pub walk: Walk,
    pub has_gitignore: bool,
    pub name: Option<String>,
    pub email: Option<String>,
    pub synced: Option<&'static str>,
    pub branch: String,
}

#[derive(Debug)]
pub struct Inspection {
    /// The chosen folder, resolved (or as given when it can't be).
    pub path: PathBuf,
    pub kind: Kind,
    /// For `Folder` and `Unborn`.
    pub plan: Option<Plan>,
}
impl Inspection {
    /// The folder the setup works in: an unborn repository's root, else the
    /// chosen folder.
    pub fn root(&self) -> &Path {
        match &self.kind {
            Kind::Unborn { root, .. } | Kind::Repository(root) => root,
            _ => &self.path,
        }
    }
    pub fn to_json(&self) -> Value {
        let path = self.path.to_string_lossy();
        match &self.kind {
            Kind::Repository(root) => {
                json!({"kind":"repository","path":path,"root":root.to_string_lossy()})
            }
            Kind::Refused(reason, detail) => {
                json!({"kind":"refused","path":path,"reason":reason,"detail":detail})
            }
            Kind::GitUnavailable(reason) => {
                json!({"kind":"git_unavailable","path":path,"reason":reason})
            }
            Kind::Folder | Kind::Unborn { .. } => {
                let unborn = matches!(self.kind, Kind::Unborn { .. });
                let plan = self.plan.as_ref().map(|plan| {
                    let walk = &plan.walk;
                    let mut warnings = vec![];
                    if walk.entries > LARGE_ENTRIES || walk.bytes > LARGE_BYTES {
                        warnings.push("large");
                    }
                    if walk.entries > LARGE_ENTRIES {
                        warnings.push("very_large");
                    }
                    if plan.synced.is_some() {
                        warnings.push("synced");
                    }
                    json!({
                        "entries": walk.entries,
                        "bytes": walk.bytes,
                        "truncated": walk.stopped.is_some(),
                        "stopped": walk.stopped,
                        "heavy_folders": walk.heavy.iter().map(|h| json!({
                            "path": h.path, "entries": h.entries, "bytes": h.bytes, "pattern": h.pattern,
                        })).collect::<Vec<_>>(),
                        "nested_repositories": walk.nested.iter().take(NESTED_LISTED).map(|n| json!({
                            "path": n.path, "inside": n.inside, "commits": n.commits,
                        })).collect::<Vec<_>>(),
                        "has_gitignore": plan.has_gitignore,
                        // Whether `project.setup` takes `exclude`: Noon writes a
                        // `.gitignore` only into a plain folder that has none.
                        "can_exclude": !unborn && !plan.has_gitignore,
                        "identity": {"name": plan.name, "email": plan.email},
                        "synced_location": plan.synced,
                        "branch": plan.branch,
                        "warnings": warnings,
                    })
                });
                json!({
                    "kind": if unborn { "unborn" } else { "folder" },
                    "path": path,
                    "root": self.root().to_string_lossy(),
                    "plan": plan,
                })
            }
        }
    }
}

/// The walk's ceiling: `ENTRY_CEILING`, or in a debug build
/// `ATLAS_TEST_SETUP_CEILING` (the suite's ceiling case).
pub fn ceiling() -> u64 {
    #[cfg(debug_assertions)]
    if let Some(n) = std::env::var("ATLAS_TEST_SETUP_CEILING")
        .ok()
        .and_then(|v| v.parse().ok())
    {
        return n;
    }
    ENTRY_CEILING
}

/// `project.inspect`: what `path` is and, for a plain folder or a repository
/// with no commits, the plan. Runs Git and walks the folder: a worker's job.
pub fn inspect(path: &str, ceiling: u64) -> Inspection {
    let given = PathBuf::from(path);
    let refused = |path: PathBuf, reason, detail: String| Inspection {
        path,
        kind: Kind::Refused(reason, detail),
        plan: None,
    };
    if !given.is_absolute() || path.contains(['\n', '\r', '\0']) {
        return refused(
            given,
            "not_a_folder",
            "Choose a folder by its full path".into(),
        );
    }
    let Ok(resolved) = given.canonicalize() else {
        return refused(given, "not_a_folder", "The folder doesn't exist".into());
    };
    if !resolved.is_dir() {
        return refused(resolved, "not_a_folder", "This isn't a folder".into());
    }
    if let Err(error) = std::fs::read_dir(&resolved) {
        return refused(resolved, "unreadable", error.to_string());
    }
    let tools = crate::tools::git_check();
    if tools["available"] != json!(true) {
        return Inspection {
            path: resolved,
            kind: Kind::GitUnavailable(tools["reason"].as_str().unwrap_or("git_unusable").into()),
            plan: None,
        };
    }
    let kind = classify(&resolved);
    let root = match &kind {
        Kind::Folder => resolved.clone(),
        Kind::Unborn { root, .. } => root.clone(),
        _ => {
            return Inspection {
                path: resolved,
                kind,
                plan: None,
            }
        }
    };
    if let Some(reason) = refusal(&root) {
        return refused(resolved, reason, root.to_string_lossy().into_owned());
    }
    let mut walk = walk(&root, Instant::now() + WALK_BUDGET, ceiling);
    if walk.stopped == Some("ceiling") {
        return refused(
            resolved,
            "too_many_entries",
            format!("More than {ceiling} files and folders"),
        );
    }
    let has_gitignore = std::fs::symlink_metadata(root.join(".gitignore")).is_ok();
    walk.nested = outermost(walk.nested);
    // What is ignored already isn't proposed, and a repository in it isn't added.
    match &kind {
        Kind::Unborn { .. } => {
            let heavy = walk.heavy.iter().map(|h| match h.pattern {
                true => h.path.clone(),
                false => format!("{}/", h.path),
            });
            let nested = walk.nested.iter().map(|n| format!("{}/", n.path));
            let ignored = ignored_by_git(&root, &heavy.chain(nested).collect::<Vec<_>>());
            walk.heavy.retain(|h| !ignored.contains(&h.path));
            walk.nested.retain(|n| !ignored.contains(&n.path));
        }
        _ if has_gitignore => {
            let lines = gitignore_lines(&root);
            walk.heavy.retain(|h| !literally_ignored(&lines, &h.path));
            walk.nested.retain(|n| {
                !Path::new(&n.path)
                    .ancestors()
                    .filter_map(Path::to_str)
                    .any(|part| !part.is_empty() && literally_ignored(&lines, part))
            });
        }
        _ => {}
    }
    walk.heavy.sort_by(|a, b| a.path.cmp(&b.path));
    // In a folder that is ignored already, nothing changes for them.
    let listed: Vec<&str> = walk.heavy.iter().map(|h| h.path.as_str()).collect();
    walk.nested.retain(|n| {
        n.inside
            .as_deref()
            .is_none_or(|heavy| listed.contains(&heavy))
    });
    let branch = match &kind {
        Kind::Unborn { branch, .. } => branch.clone(),
        _ => BRANCH.into(),
    };
    let (name, email) = (config(&root, "user.name"), config(&root, "user.email"));
    Inspection {
        path: resolved,
        plan: Some(Plan {
            walk,
            has_gitignore,
            name,
            email,
            synced: synced_location(&root),
            branch,
        }),
        kind,
    }
}

/// Git's answer for the folder: a repository (with its root), one with no
/// commit, none (`Folder`), or a refusal when Git can't say (a folder inside
/// `.git`, a repository Git won't read).
fn classify(path: &Path) -> Kind {
    let top = match crate::workspace::git(path, &["rev-parse", "--show-toplevel"]) {
        Ok(top) if !top.is_empty() => top,
        Ok(_) => return Kind::Refused("git_error", "Git found no work tree here".into()),
        Err(error) => {
            let message = format!("{error:#}");
            if message.contains("not a git repository") {
                return Kind::Folder;
            }
            return Kind::Refused("git_error", message.trim().to_owned());
        }
    };
    let root = PathBuf::from(&top)
        .canonicalize()
        .unwrap_or_else(|_| PathBuf::from(top));
    if crate::workspace::git(&root, &["rev-parse", "--verify", "-q", "HEAD^{commit}"]).is_ok() {
        return Kind::Repository(root);
    }
    let branch = crate::workspace::git(&root, &["symbolic-ref", "--short", "-q", "HEAD"])
        .ok()
        .filter(|b| !b.is_empty())
        .unwrap_or_else(|| BRANCH.into());
    Kind::Unborn { root, branch }
}

/// The account's home folders: `$HOME` and the account's own (they differ in
/// the suites, which point `HOME` at a disposable folder).
pub fn homes() -> Vec<PathBuf> {
    let mut homes: Vec<PathBuf> = std::env::var_os("HOME")
        .map(PathBuf::from)
        .into_iter()
        .collect();
    let mut record: libc::passwd = unsafe { std::mem::zeroed() };
    let mut buffer = vec![0 as libc::c_char; 16 * 1024];
    let mut found: *mut libc::passwd = std::ptr::null_mut();
    let ok = unsafe {
        libc::getpwuid_r(
            libc::getuid(),
            &mut record,
            buffer.as_mut_ptr(),
            buffer.len(),
            &mut found,
        ) == 0
            && !found.is_null()
            && !record.pw_dir.is_null()
    };
    if ok {
        let dir = unsafe { std::ffi::CStr::from_ptr(record.pw_dir) }
            .to_bytes()
            .to_vec();
        homes.push(PathBuf::from(OsString::from_vec(dir)));
    }
    homes
        .into_iter()
        .filter(|h| h.is_absolute())
        .map(|h| h.canonicalize().unwrap_or(h))
        .collect()
}

/// Why Noon won't set up version control in `root` (resolved), if it won't:
/// folders people pick by mistake, compared as resolved paths (never by
/// Finder's localized names), and folders it can't write.
pub fn refusal(root: &Path) -> Option<&'static str> {
    let homes = homes();
    if homes.iter().any(|h| h == root) {
        return Some("home");
    }
    let parent = root.parent();
    let mounted = parent
        .and_then(|p| std::fs::metadata(p).ok())
        .zip(std::fs::metadata(root).ok());
    if parent.is_none()
        || parent == Some(Path::new("/Volumes"))
        || mounted.is_some_and(|(p, r)| p.dev() != r.dev())
    {
        return Some("volume_root");
    }
    let mut system: Vec<PathBuf> = homes
        .iter()
        .flat_map(|h| {
            [
                "Desktop",
                "Documents",
                "Downloads",
                "Library",
                "Applications",
            ]
            .map(|f| h.join(f))
        })
        .collect();
    system.extend(
        [
            "/Applications",
            "/Library",
            "/System",
            "/Users",
            "/private",
            "/usr",
            "/bin",
            "/sbin",
            "/etc",
            "/var",
            "/tmp",
            "/opt",
            "/cores",
        ]
        .map(PathBuf::from),
    );
    if system
        .iter()
        .any(|s| s.canonicalize().as_deref().unwrap_or(s) == root)
    {
        return Some("system_folder");
    }
    let raw = std::ffi::CString::new(root.as_os_str().as_bytes()).ok()?;
    if unsafe { libc::access(raw.as_ptr(), libc::W_OK) } != 0 {
        return Some("unwritable");
    }
    None
}

/// Whether the folder is kept by a syncing client: iCloud Drive
/// (`~/Library/Mobile Documents/`), Dropbox (a `Dropbox` folder on the way),
/// or another File Provider client (`~/Library/CloudStorage/`).
pub fn synced_location(root: &Path) -> Option<&'static str> {
    let homes = homes();
    let under = |folder: &str| homes.iter().any(|h| root.starts_with(h.join(folder)));
    let dropbox = root.components().any(|c| {
        let name = c.as_os_str().to_string_lossy();
        name == "Dropbox" || name.starts_with("Dropbox (") || name.starts_with("Dropbox-")
    });
    if under("Library/Mobile Documents") {
        Some("icloud")
    } else if dropbox {
        Some("dropbox")
    } else if under("Library/CloudStorage") {
        Some("cloud_storage")
    } else {
        None
    }
}

/// `git config --get key` as the user's Git resolves it in `root` (the
/// repository's, the global and the system configuration).
pub fn config(root: &Path, key: &str) -> Option<String> {
    let mut command = crate::git_ops::user_git(root);
    command.args(["config", "--get", key]);
    let ran = crate::git_ops::execute(
        command,
        Duration::from_secs(10),
        &AtomicBool::new(false),
        crate::git_ops::STOP,
    )
    .ok()?;
    let value = ran.output.trim();
    (ran.success() && !value.is_empty()).then(|| value.to_owned())
}

/// The root `.gitignore`'s lines, at most 1 MiB, never through a link.
fn gitignore_lines(root: &Path) -> Vec<String> {
    let path = root.join(".gitignore");
    if !std::fs::symlink_metadata(&path).is_ok_and(|m| m.is_file() && m.len() <= 1 << 20) {
        return vec![];
    }
    std::fs::read(&path)
        .map(|b| {
            String::from_utf8_lossy(&b)
                .lines()
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default()
}

/// For a plain folder (no Git to ask): whether a line of its `.gitignore`
/// names the folder literally: its name or its path, with or without
/// the leading and trailing `/`. Patterns aren't evaluated, so a folder a
/// wildcard covers is still proposed (and `git add` leaves it out anyway).
fn literally_ignored(lines: &[String], path: &str) -> bool {
    let name = path.rsplit('/').next().unwrap_or(path);
    lines.iter().any(|line| {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with('!') {
            return false;
        }
        let bare = line.trim_end_matches('/');
        if bare.starts_with('/') {
            return bare.trim_start_matches('/') == path;
        }
        bare == name || bare == path
    })
}

/// For a repository with no commits: the paths (a folder's ends in `/`) Git already ignores
/// (`git check-ignore`, hooks and fsmonitor off; one path per line, so a
/// name with a line break stays proposed).
fn ignored_by_git(root: &Path, paths: &[String]) -> std::collections::HashSet<String> {
    let mut found = std::collections::HashSet::new();
    for chunk in paths.chunks(500) {
        let mut command = Command::new(crate::platform::git());
        command
            .arg("-C")
            .arg(root)
            .args(["-c", "core.quotePath=false", "check-ignore", "--"]);
        command.args(chunk);
        command.stdin(Stdio::null());
        std::os::unix::process::CommandExt::process_group(&mut command, 0);
        crate::workspace::clean_git(&mut command);
        let Ok(ran) = crate::git_ops::execute(
            command,
            Duration::from_secs(10),
            &AtomicBool::new(false),
            crate::git_ops::STOP,
        ) else {
            continue;
        };
        for path in ran.output.lines() {
            found.insert(path.trim_end_matches('/').to_owned());
        }
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn folder() -> tempfile::TempDir {
        tempfile::tempdir().unwrap()
    }
    fn touch(root: &Path, rel: &str) {
        let path = root.join(rel);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, b"x").unwrap();
    }
    fn far() -> Instant {
        Instant::now() + Duration::from_secs(60)
    }

    #[test]
    fn heavy_folders_are_found_at_any_depth_with_their_conditions() {
        let dir = folder();
        let root = dir.path();
        touch(root, "node_modules/a/index.js");
        touch(root, "packages/web/node_modules/b/index.js");
        touch(root, "packages/web/node_modules/b/node_modules/c.js");
        touch(root, "target/debug/out"); // no Cargo.toml beside it
        touch(root, "crate/Cargo.toml");
        touch(root, "crate/target/debug/out");
        touch(root, "web/build/app.js"); // no manifest beside it
        touch(root, "app/package.json");
        touch(root, "app/dist/app.js");
        touch(root, "ruby/vendor/bundle/gem.rb");
        touch(root, "bundle/x"); // not under vendor
        touch(root, "src/.DS_Store");
        touch(root, ".DS_Store");
        touch(root, ".git/HEAD");
        let walk = walk(root, far(), ENTRY_CEILING);
        let mut paths: Vec<_> = walk.heavy.iter().map(|h| h.path.as_str()).collect();
        paths.sort();
        assert_eq!(
            paths,
            [
                ".DS_Store",
                "app/dist",
                "crate/target",
                "node_modules",
                "packages/web/node_modules",
                "ruby/vendor/bundle"
            ]
        );
        let nested = walk
            .heavy
            .iter()
            .find(|h| h.path == "packages/web/node_modules")
            .unwrap();
        // b, b/index.js, b/node_modules, b/node_modules/c.js: the inner
        // node_modules is part of the outer one, not proposed apart.
        assert_eq!((nested.entries, nested.bytes), (4, 2));
        let finder = walk.heavy.iter().find(|h| h.pattern).unwrap();
        assert_eq!((finder.entries, finder.bytes), (2, 2));
        assert!(walk.stopped.is_none());
    }

    #[test]
    fn the_walk_stops_at_the_ceiling_and_never_follows_links() {
        let dir = folder();
        let root = dir.path();
        for i in 0..50 {
            touch(root, &format!("f{i}"));
        }
        let walk_capped = walk(root, far(), 10);
        assert_eq!(
            (walk_capped.entries, walk_capped.stopped),
            (10, Some("ceiling"))
        );
        // A loop and a link to `/`: counted as one entry each, never entered.
        let loops = folder();
        std::os::unix::fs::symlink(loops.path(), loops.path().join("loop")).unwrap();
        std::os::unix::fs::symlink("/", loops.path().join("root")).unwrap();
        touch(loops.path(), "a/b");
        let counted = walk(loops.path(), far(), ENTRY_CEILING);
        assert_eq!((counted.entries, counted.stopped), (4, None));
        // An expired budget stops it (checked every 1,024 entries).
        let many = folder();
        for i in 0..1100 {
            touch(many.path(), &format!("f{i}"));
        }
        assert_eq!(
            walk(many.path(), Instant::now(), ENTRY_CEILING).stopped,
            Some("deadline")
        );
    }

    #[test]
    fn a_gitignore_line_naming_the_folder_skips_it() {
        let heavy = |path: &str| Heavy {
            path: path.into(),
            entries: 0,
            bytes: 0,
            pattern: false,
        };
        let lines: Vec<String> = ["# node_modules", "/build/", "node_modules/", "!coverage"]
            .map(str::to_owned)
            .to_vec();
        assert!(literally_ignored(&lines, "node_modules"));
        assert!(literally_ignored(&lines, "a/b/node_modules"));
        assert!(literally_ignored(&lines, "build"));
        assert!(!literally_ignored(&lines, "app/build"));
        assert!(!literally_ignored(&lines, "coverage"));
    }

    #[test]
    fn refusals_are_by_resolved_path() {
        let homes = homes();
        let home = homes.first().unwrap();
        assert_eq!(refusal(home), Some("home"));
        assert_eq!(refusal(Path::new("/")), Some("volume_root"));
        #[cfg(target_os = "macos")]
        assert_eq!(
            refusal(&Path::new("/Applications").canonicalize().unwrap()),
            Some("system_folder")
        );
        if let Ok(desktop) = home.join("Desktop").canonicalize() {
            assert_eq!(refusal(&desktop), Some("system_folder"));
        }
        let dir = folder();
        let root = dir.path().canonicalize().unwrap();
        assert_eq!(refusal(&root), None);
        let mut permissions = fs::metadata(&root).unwrap().permissions();
        std::os::unix::fs::PermissionsExt::set_mode(&mut permissions, 0o500);
        fs::set_permissions(&root, permissions).unwrap();
        let unwritable = refusal(&root);
        let mut back = fs::metadata(&root).unwrap().permissions();
        std::os::unix::fs::PermissionsExt::set_mode(&mut back, 0o700);
        fs::set_permissions(&root, back).unwrap();
        // root ignores permissions (a Linux container): nothing to check then.
        if unsafe { libc::geteuid() } != 0 {
            assert_eq!(unwritable, Some("unwritable"));
        }
    }

    #[test]
    fn synced_locations_are_named() {
        let home = homes().remove(0);
        assert_eq!(
            synced_location(&home.join("Library/Mobile Documents/com~apple~CloudDocs/p")),
            Some("icloud")
        );
        assert_eq!(
            synced_location(&home.join("Library/CloudStorage/Dropbox/p")),
            Some("dropbox")
        );
        assert_eq!(
            synced_location(&home.join("Library/CloudStorage/GoogleDrive-a/p")),
            Some("cloud_storage")
        );
        assert_eq!(
            synced_location(Path::new("/Users/x/Dropbox (Personal)/p")),
            Some("dropbox")
        );
        assert_eq!(synced_location(&home.join("code/p")), None);
    }

    #[test]
    fn inspect_classifies_folders_and_repositories() {
        let dir = folder();
        let root = dir.path().canonicalize().unwrap();
        let plain = root.join("plain");
        touch(&plain, "src/main.rs");
        touch(&plain, "node_modules/x.js");
        let inspection = inspect(plain.to_str().unwrap(), ENTRY_CEILING);
        // A temporary folder inside a repository (a CI checkout) is a repository.
        if matches!(inspection.kind, Kind::Repository(_)) {
            return;
        }
        let value = inspection.to_json();
        assert_eq!(value["kind"], "folder", "{value}");
        assert_eq!(value["plan"]["entries"], 4);
        assert_eq!(value["plan"]["heavy_folders"][0]["path"], "node_modules");
        assert_eq!(value["plan"]["can_exclude"], true);
        assert_eq!(value["plan"]["branch"], "main");
        let missing = inspect(root.join("missing").to_str().unwrap(), ENTRY_CEILING).to_json();
        assert_eq!(
            (missing["kind"].as_str(), missing["reason"].as_str()),
            (Some("refused"), Some("not_a_folder"))
        );
        assert_eq!(
            inspect("relative", ENTRY_CEILING).to_json()["reason"],
            "not_a_folder"
        );
        let file = root.join("file");
        fs::write(&file, b"x").unwrap();
        assert_eq!(
            inspect(file.to_str().unwrap(), ENTRY_CEILING).to_json()["reason"],
            "not_a_folder"
        );
        let git = |dir: &Path, args: &[&str]| {
            assert!(Command::new("git")
                .arg("-C")
                .arg(dir)
                .args(args)
                .output()
                .unwrap()
                .status
                .success());
        };
        let repo = root.join("repo");
        touch(&repo, "sub/a.txt");
        git(&repo, &["init", "-q", "-b", "trunk"]);
        let unborn = inspect(repo.join("sub").to_str().unwrap(), ENTRY_CEILING).to_json();
        assert_eq!(unborn["kind"], "unborn", "{unborn}");
        assert_eq!(unborn["root"], repo.to_str().unwrap());
        assert_eq!(unborn["plan"]["branch"], "trunk");
        assert_eq!(unborn["plan"]["can_exclude"], false);
        git(&repo, &["add", "-A"]);
        git(
            &repo,
            &[
                "-c",
                "user.name=T",
                "-c",
                "user.email=t@e.invalid",
                "commit",
                "-qm",
                "c",
            ],
        );
        let committed = inspect(repo.join("sub").to_str().unwrap(), ENTRY_CEILING).to_json();
        assert_eq!(
            (committed["kind"].as_str(), committed["root"].as_str()),
            (Some("repository"), repo.to_str())
        );
        let capped = inspect(plain.to_str().unwrap(), 2).to_json();
        assert_eq!(capped["reason"], "too_many_entries");
    }
}
