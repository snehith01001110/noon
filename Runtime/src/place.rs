//! XP4: where a file an agent touched outside its task's workspace is: the
//! imported project whose repository holds it, and whether it is in that
//! project's own folder or in another checkout (a task's workspace, another
//! worktree). The hook process resolves a path once, read-only: the nearest
//! `.git` above it, its common Git folder, the project registered with that
//! common folder. Nothing is recorded for a path in no imported project.
use serde::{Deserialize, Serialize};
use std::io::Read as _;
use std::path::{Path, PathBuf};

/// Which checkout of a project holds a file.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Checkout {
    /// The project's own (registered) folder.
    Folder,
    /// Any other checkout of its repository.
    Other,
}

/// A project and checkout, as journal records and last touches carry it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlaceRef {
    pub project: String,
    pub checkout: Checkout,
}

impl PlaceRef {
    pub fn valid(&self) -> bool {
        crate::provider::safe_id(&self.project, 128)
    }
}

/// A file in an imported project: its place and its path in that checkout.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Place {
    pub at: PlaceRef,
    pub file_id: String,
}

/// The checkout holding `path`: its top folder (the nearest ancestor with
/// `.git`, a folder or a worktree's `gitdir:` file) and its repository's common
/// Git folder, both canonical. `None` outside any checkout.
pub fn checkout_of(path: &Path) -> Option<(PathBuf, PathBuf)> {
    let (top, common) = find_checkout(path)?;
    Some((top.canonicalize().ok()?, common))
}

/// The nearest folder at or above `path` (as spelled) with a `.git`, and its
/// repository's common Git folder (canonical).
fn find_checkout(path: &Path) -> Option<(PathBuf, PathBuf)> {
    let mut folder = Some(path);
    while let Some(here) = folder {
        let git = here.join(".git");
        if let Ok(metadata) = std::fs::symlink_metadata(&git) {
            let common = if metadata.is_dir() {
                git.canonicalize().ok()?
            } else if metadata.is_file() && metadata.len() < 4096 {
                let text = std::fs::read_to_string(&git).ok()?;
                let gitdir = here.join(text.strip_prefix("gitdir:")?.trim());
                // Never waits, as a FIFO there would hold the agent's hook.
                let mut relative = String::new();
                match crate::skills::open_regular(&gitdir.join("commondir"))
                    .map(|file| file.take(4096).read_to_string(&mut relative))
                {
                    Some(Ok(_)) => gitdir.join(relative.trim()),
                    _ => gitdir,
                }
                .canonicalize()
                .ok()?
            } else {
                return None;
            };
            return Some((here.to_path_buf(), common));
        }
        folder = here.parent();
    }
    None
}

struct Project {
    id: String,
    name: String,
    root: PathBuf,
    /// The root as registered (it may differ from the canonical one by a link).
    registered: PathBuf,
    common: PathBuf,
}

/// The imported projects of a data folder (id, root, common folder), read
/// once, read-only, and the folder holding the tasks' workspaces.
pub struct Projects(Vec<Project>, Vec<PathBuf>);

impl Projects {
    /// Opens `<data>/atlas.sqlite3` read-only (1 s busy timeout) and reads the
    /// visible projects; any failure is `None`.
    pub fn read(data: &Path) -> Option<Projects> {
        let db = crate::database::Database::open_read_only(&data.join("atlas.sqlite3")).ok()?;
        let mut statement = db
            .0
            .prepare(
                "SELECT id,path,common_dir,name FROM projects WHERE NOT EXISTS(SELECT 1 FROM metadata WHERE key='removed_project:' || projects.id) ORDER BY rowid",
            )
            .ok()?;
        let rows = statement
            .query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                ))
            })
            .ok()?;
        let mut projects = Vec::new();
        for row in rows {
            let (id, registered, common, name) = row.ok()?;
            // A project whose folder is gone can't hold a file; one whose
            // repository can't be resolved is skipped.
            let (Ok(root), Ok(common)) = (
                Path::new(&registered).canonicalize(),
                Path::new(&common).canonicalize(),
            ) else {
                continue;
            };
            projects.push(Project {
                id,
                name,
                root,
                registered: registered.into(),
                common,
            });
        }
        let workspaces = data.join("workspaces");
        let mut folders = vec![workspaces.clone()];
        folders.extend(workspaces.canonicalize().ok());
        Some(Projects(projects, folders))
    }

    /// From the hook's environment (`ATLAS_DATA_DIR`).
    pub fn from_env() -> Option<Projects> {
        let data = std::env::var_os(crate::agents::hooks::DATA_ENV)?;
        if data.is_empty() {
            return None;
        }
        Self::read(Path::new(&data))
    }

    /// A project's name (XP10's note says it).
    pub fn name(&self, id: &str) -> Option<&str> {
        self.0.iter().find(|p| p.id == id).map(|p| p.name.as_str())
    }

    /// Whether `path` is under an imported project's own folder or the tasks'
    /// workspaces, by its spelling only (nothing on disk is looked at), so a
    /// shell command's path elsewhere is never examined.
    pub fn may_hold(&self, path: &Path) -> bool {
        self.0
            .iter()
            .any(|p| path.starts_with(&p.root) || path.starts_with(&p.registered))
            || self.1.iter().any(|w| path.starts_with(w))
    }

    #[cfg(test)]
    pub fn of(projects: &[(&str, &Path, &Path)]) -> Projects {
        Projects(
            projects
                .iter()
                .map(|(id, root, common)| Project {
                    id: (*id).into(),
                    name: (*id).into(),
                    root: root.canonicalize().unwrap(),
                    registered: root.to_path_buf(),
                    common: common.canonicalize().unwrap(),
                })
                .collect(),
            Vec::new(),
        )
    }
}

/// A hook's `path` as an absolute path: empty, NUL-holding or over 4,096
/// bytes is `None`; a relative one joins `cwd` (none: `None`).
pub fn absolute(cwd: Option<&Path>, path: &str) -> Option<PathBuf> {
    if path.is_empty() || path.contains('\0') || path.len() > 4096 {
        return None;
    }
    let path = Path::new(path);
    if path.is_absolute() {
        Some(path.to_path_buf())
    } else {
        cwd.map(|cwd| cwd.join(path))
    }
}

/// `path` with `.` and `..` resolved by spelling (a `..` above the root: `None`).
pub(crate) fn lexical(path: &Path) -> Option<PathBuf> {
    let mut out = PathBuf::new();
    for component in path.components() {
        match component {
            std::path::Component::CurDir => {}
            std::path::Component::ParentDir => {
                if !out.pop() {
                    return None;
                }
            }
            other => out.push(other),
        }
    }
    Some(out)
}

/// Where a hook's `path` (relative ones against `cwd`) is: a regular file
/// outside `workspace`, in a checkout of an imported project. The nearest
/// `.git` wins, so a file of an imported repository nested in another project
/// is the inner project's.
pub fn locate(
    projects: &Projects,
    workspace: &Path,
    cwd: Option<&Path>,
    path: &str,
) -> Option<Place> {
    let full = lexical(&absolute(cwd, path)?)?;
    let root = workspace.canonicalize().ok()?;
    if full.starts_with(workspace) || full.canonicalize().ok()?.starts_with(&root) {
        return None;
    }
    // The checkout as the path spells it: no link at or below its top (a link
    // above it, as macOS's /var, is the system's).
    let (spelled, common) = find_checkout(full.parent()?)?;
    if std::fs::symlink_metadata(&spelled)
        .ok()?
        .file_type()
        .is_symlink()
    {
        return None;
    }
    let top = spelled.canonicalize().ok()?;
    let project = projects.0.iter().find(|p| p.common == common)?;
    let file_id = crate::provider::file_identity(&spelled, &full)?;
    Some(Place {
        at: PlaceRef {
            project: project.id.clone(),
            checkout: if top == project.root {
                Checkout::Folder
            } else {
                Checkout::Other
            },
        },
        file_id,
    })
}

/// XP8: one of the task's copies of other projects, as the supervisor's
/// specification and the hook commands' environment (`ATLAS_TASK_COPIES`) give
/// them: no database read.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CopySpec {
    pub session_id: String,
    pub project_id: String,
    pub name: String,
    pub workspace: String,
    /// The project's own folder.
    pub folder: String,
    pub git_common_dir: String,
    /// XP10: cleaned up since the task started: no watcher, no working folder,
    /// never a copy for the hooks; the brief says it was removed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub removed: bool,
}

/// The variable holding the task's copies (JSON), for every provider.
pub const COPIES_ENV: &str = "ATLAS_TASK_COPIES";

/// The task's copies from the hook's environment; none when absent or unreadable.
pub fn copies_from_env() -> Vec<CopySpec> {
    all_copies_from_env()
        .into_iter()
        .filter(|c| !c.removed)
        .collect()
}

/// Every copy the variable names, removed ones too (the brief's).
pub fn all_copies_from_env() -> Vec<CopySpec> {
    std::env::var(COPIES_ENV)
        .ok()
        .and_then(|text| serde_json::from_str(&text).ok())
        .unwrap_or_default()
}

/// A hook's `path` in one of the task's copies: the copy's session and the
/// file's identity in that workspace (a regular file, no link, nothing under
/// `.git`, as in the task's own workspace).
pub fn in_copy(copies: &[CopySpec], cwd: Option<&Path>, path: &str) -> Option<(String, String)> {
    if copies.is_empty() {
        return None;
    }
    let full = lexical(&absolute(cwd, path)?)?;
    copies.iter().find_map(|copy| {
        let workspace = Path::new(&copy.workspace);
        in_workspace(workspace, &full)
            .then(|| {
                crate::provider::file_identity(workspace, &full)
                    .map(|id| (copy.session_id.clone(), id))
            })
            .flatten()
    })
}

/// A hook call's projects, read from the database the first time a path
/// outside the task's workspace needs them, and never otherwise.
#[derive(Default)]
pub struct Lazy(std::cell::OnceCell<Option<Projects>>, pub Vec<CopySpec>);

impl Lazy {
    /// With the task's copies (XP8), which are never places.
    pub fn with_copies(copies: Vec<CopySpec>) -> Lazy {
        Lazy(Default::default(), copies)
    }
    pub fn get(&self) -> Option<&Projects> {
        self.0.get_or_init(Projects::from_env).as_ref()
    }
    /// One that never reads: nothing outside the workspace is placed.
    #[cfg(test)]
    pub fn none() -> Lazy {
        let lazy = Lazy::default();
        let _ = lazy.0.set(None);
        lazy
    }
    #[cfg(test)]
    pub fn of(projects: Projects) -> Lazy {
        let lazy = Lazy::default();
        let _ = lazy.0.set(Some(projects));
        lazy
    }
}

/// Whether a hook's `path` (relative ones against `cwd`) is, by its spelling or
/// once resolved, inside `workspace`; nothing that is needs the database.
fn in_workspace(workspace: &Path, path: &Path) -> bool {
    path.starts_with(workspace)
        || workspace.canonicalize().is_ok_and(|root| {
            path.starts_with(&root) || path.canonicalize().is_ok_and(|p| p.starts_with(&root))
        })
}

/// A file tool's path that names no workspace file: its place, when it is a file
/// of an imported project outside the workspace.
pub fn file_tool(lazy: &Lazy, workspace: &Path, cwd: Option<&Path>, path: &str) -> Option<Place> {
    let full = lexical(&absolute(cwd, path)?)?;
    if in_workspace(workspace, &full)
        || lazy
            .1
            .iter()
            .any(|c| in_workspace(Path::new(&c.workspace), &full))
    {
        return None;
    }
    locate(lazy.get()?, workspace, cwd, path)
}

/// A shell command's reads in the workspace (file ids) and in imported projects.
/// (XP8: the reads in the task's copies are reads too, with the copy's session.)
pub type ShellReads = (
    Vec<(crate::shell_reads::Access, String, Option<String>)>,
    Vec<(crate::shell_reads::Access, Place)>,
);

/// A shell command's plainly read or searched files: the workspace's (as
/// `shell_reads::files` gives them) and, after them, those in imported projects.
pub fn shell_reads(lazy: &Lazy, command: &str, cwd: Option<&Path>, workspace: &Path) -> ShellReads {
    let in_copies = |p: &Path| lazy.1.iter().any(|c| p.starts_with(&c.workspace));
    let may_look =
        |p: &Path| in_copies(p) || lazy.get().is_some_and(|projects| projects.may_hold(p));
    let mut inside = Vec::new();
    let mut elsewhere = Vec::new();
    for found in crate::shell_reads::files_in(command, cwd, workspace, &may_look) {
        match found {
            crate::shell_reads::Found::Workspace(access, id) => inside.push((access, id, None)),
            crate::shell_reads::Found::Elsewhere(access, path) => {
                if let Some((copy, id)) = path.to_str().and_then(|p| in_copy(&lazy.1, None, p)) {
                    inside.push((access, id, Some(copy)));
                } else if let Some(place) = path
                    .to_str()
                    .and_then(|p| locate(lazy.get()?, workspace, None, p))
                {
                    elsewhere.push((access, place));
                }
            }
        }
    }
    (inside, elsewhere)
}

/// The files a shell command plainly writes (AF1's forms) in imported projects
/// outside the workspace.
pub fn shell_writes(
    lazy: &Lazy,
    command: &str,
    cwd: Option<&Path>,
    workspace: &Path,
) -> Vec<Place> {
    let mut found: Vec<Place> = Vec::new();
    for target in crate::shell_writes::targets(command, cwd) {
        let Some(text) = target.to_str() else {
            continue;
        };
        if let Some(place) = file_tool(lazy, workspace, None, text) {
            if !found.contains(&place) {
                found.push(place);
            }
        }
    }
    found
}

/// Codex: the files a patch names (`agents::hooks::patch_paths`, relative ones
/// against the payload's `cwd`), in imported projects outside the workspace.
pub fn patched(lazy: &Lazy, patch: &str, cwd: Option<&Path>, workspace: &Path) -> Vec<Place> {
    let mut found: Vec<Place> = Vec::new();
    let input = serde_json::Value::String(patch.to_owned());
    for path in crate::agents::hooks::patch_paths(&input)
        .iter()
        .take(crate::shell_writes::FILE_LIMIT)
    {
        if let Some(place) = file_tool(lazy, workspace, cwd, path) {
            if !found.contains(&place) {
                found.push(place);
            }
        }
    }
    found
}

/// The server's check of an activity's place: its project must be registered
/// and visible, else the record keeps only N10's count (no file, no place). A
/// record without a place is unchanged.
pub fn checked(
    db: &crate::database::Database,
    activity: &crate::provider::ClaudeActivity,
) -> (Option<String>, Option<PlaceRef>) {
    match &activity.place {
        Some(place) if db.require_visible_project(&place.project).is_err() => (None, None),
        place => (activity.file_id.clone(), place.clone()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    fn git(dir: &Path, args: &[&str]) {
        let out = Command::new("git")
            .args(args)
            .current_dir(dir)
            .env_remove("GIT_TRACE2")
            .env_remove("GIT_TRACE2_EVENT")
            .env_remove("GIT_TRACE2_PERF")
            .env_remove("GIT_DIR")
            .env_remove("GIT_WORK_TREE")
            .output()
            .unwrap();
        assert!(out.status.success(), "{:?}", out);
    }

    #[test]
    fn a_fifo_for_a_worktrees_commondir_is_never_waited_on() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let (tree, admin) = (root.join("tree"), root.join("admin"));
        std::fs::create_dir_all(&tree).unwrap();
        std::fs::create_dir_all(&admin).unwrap();
        std::fs::write(tree.join(".git"), format!("gitdir: {}\n", admin.display())).unwrap();
        let made = Command::new("mkfifo").arg(admin.join("commondir")).status();
        assert!(made.unwrap().success());
        let (found, seen) = std::sync::mpsc::channel();
        std::thread::spawn(move || found.send(checkout_of(&tree)));
        let seen = seen.recv_timeout(std::time::Duration::from_secs(10));
        assert_eq!(seen.expect("waited on the FIFO").unwrap().1, admin);
    }

    fn repository(dir: &Path) {
        std::fs::create_dir_all(dir).unwrap();
        git(dir, &["init", "-q"]);
        std::fs::write(dir.join("a.txt"), "a").unwrap();
        git(dir, &["add", "a.txt"]);
        git(
            dir,
            &[
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@t",
                "commit",
                "-qm",
                "a",
            ],
        );
    }

    struct Fixture {
        _dir: tempfile::TempDir,
        a: PathBuf,
        a_task: PathBuf,
        a_second: PathBuf,
        b: PathBuf,
        b_tree: PathBuf,
        c: PathBuf,
        nested: PathBuf,
        loose: PathBuf,
        projects: Projects,
    }

    fn fixture() -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        // A space in every path, as in Noon's own task workspaces.
        let root = dir.path().canonicalize().unwrap().join("with space");
        std::fs::create_dir(&root).unwrap();
        let (a, b, c) = (root.join("a"), root.join("b"), root.join("c"));
        for repo in [&a, &b, &c] {
            repository(repo);
        }
        let (a_task, a_second, b_tree) = (
            root.join("a-task"),
            root.join("a-second"),
            root.join("b-tree"),
        );
        git(&a, &["worktree", "add", "-q", a_task.to_str().unwrap()]);
        git(&a, &["worktree", "add", "-q", a_second.to_str().unwrap()]);
        git(&b, &["worktree", "add", "-q", b_tree.to_str().unwrap()]);
        // A registered repository nested inside B's folder.
        let nested = b.join("vendor/inner");
        repository(&nested);
        let loose = root.join("loose");
        std::fs::create_dir(&loose).unwrap();
        std::fs::write(loose.join("l.txt"), "l").unwrap();
        let projects = Projects::of(&[
            ("A", &a, &a.join(".git")),
            ("B", &b, &b.join(".git")),
            ("N", &nested, &nested.join(".git")),
        ]);
        Fixture {
            _dir: dir,
            a,
            a_task,
            a_second,
            b,
            b_tree,
            c,
            nested,
            loose,
            projects,
        }
    }

    fn place(f: &Fixture, path: &Path) -> Option<(String, Checkout, String)> {
        locate(&f.projects, &f.a_task, None, path.to_str().unwrap()).map(|p| {
            (
                p.at.project,
                p.at.checkout,
                String::from_utf8(
                    base64::Engine::decode(&base64::engine::general_purpose::STANDARD, p.file_id)
                        .unwrap(),
                )
                .unwrap(),
            )
        })
    }

    #[test]
    fn each_checkout_of_each_imported_project_is_found() {
        let f = fixture();
        assert_eq!(
            place(&f, &f.b.join("a.txt")),
            Some(("B".into(), Checkout::Folder, "a.txt".into()))
        );
        assert_eq!(
            place(&f, &f.b_tree.join("a.txt")),
            Some(("B".into(), Checkout::Other, "a.txt".into()))
        );
        assert_eq!(
            place(&f, &f.a.join("a.txt")),
            Some(("A".into(), Checkout::Folder, "a.txt".into()))
        );
        assert_eq!(
            place(&f, &f.a_second.join("a.txt")),
            Some(("A".into(), Checkout::Other, "a.txt".into()))
        );
        // The nearest `.git` wins: the nested registered repository is its own project.
        assert_eq!(
            place(&f, &f.nested.join("a.txt")),
            Some(("N".into(), Checkout::Folder, "a.txt".into()))
        );
    }

    #[test]
    fn nothing_outside_an_imported_project_or_inside_the_workspace() {
        let f = fixture();
        // The task's own workspace is never a place.
        assert_eq!(place(&f, &f.a_task.join("a.txt")), None);
        // An unregistered repository, a loose file, a folder, a missing file.
        assert_eq!(place(&f, &f.c.join("a.txt")), None);
        assert_eq!(place(&f, &f.loose.join("l.txt")), None);
        assert_eq!(place(&f, &f.b), None);
        assert_eq!(place(&f, &f.b.join("missing.txt")), None);
        // A path through a link, and under `.git`.
        std::os::unix::fs::symlink(&f.b, f.loose.join("link")).unwrap();
        assert_eq!(place(&f, &f.loose.join("link/a.txt")), None);
        assert_eq!(place(&f, &f.b.join(".git/HEAD")), None);
        for bad in ["", "a\0b", &"x".repeat(5000)] {
            assert!(locate(&f.projects, &f.a_task, Some(&f.b), bad).is_none());
        }
    }

    #[test]
    fn a_relative_path_uses_cwd() {
        let f = fixture();
        let found = locate(&f.projects, &f.a_task, Some(&f.b), "a.txt").unwrap();
        assert_eq!(
            found.at,
            PlaceRef {
                project: "B".into(),
                checkout: Checkout::Folder
            }
        );
        let found = locate(&f.projects, &f.a_task, Some(&f.a_task), "../b-tree/a.txt").unwrap();
        assert_eq!(
            found.at,
            PlaceRef {
                project: "B".into(),
                checkout: Checkout::Other
            }
        );
        assert!(locate(&f.projects, &f.a_task, None, "a.txt").is_none());
    }

    #[test]
    fn projects_are_read_from_the_database_read_only() {
        let f = fixture();
        let data = f._dir.path().join("data");
        std::fs::create_dir(&data).unwrap();
        let db = crate::database::Database::open(&data.join("atlas.sqlite3")).unwrap();
        for (id, root) in [("A", &f.a), ("B", &f.b), ("gone", &f.c)] {
            db.0.execute(
                "INSERT INTO projects(id,name,path,common_dir) VALUES(?1,?1,?2,?3)",
                rusqlite::params![
                    id,
                    root.to_str().unwrap(),
                    root.join(".git").to_str().unwrap()
                ],
            )
            .unwrap();
        }
        db.0.execute(
            "INSERT INTO metadata(key,value) VALUES('removed_project:gone','1')",
            [],
        )
        .unwrap();
        drop(db);
        let projects = Projects::read(&data).unwrap();
        assert_eq!(
            projects.0.iter().map(|p| p.id.as_str()).collect::<Vec<_>>(),
            ["A", "B"]
        );
        assert!(projects.may_hold(&f.b.join("a.txt")) && !projects.may_hold(&f.c.join("a.txt")));
        assert!(projects.may_hold(&data.join("workspaces/x/a.txt")));
        assert!(Projects::read(&f._dir.path().join("none")).is_none());
        let found = locate(
            &projects,
            &f.a_task,
            None,
            f.b.join("a.txt").to_str().unwrap(),
        )
        .unwrap();
        assert_eq!(found.at.project, "B");
    }

    #[test]
    fn hook_helpers_place_file_tools_shell_commands_and_patches() {
        let f = fixture();
        let projects = Projects::of(&[
            ("A", &f.a, &f.a.join(".git")),
            ("B", &f.b, &f.b.join(".git")),
        ]);
        let lazy = Lazy::of(projects);
        let b = f.b.to_str().unwrap();
        // A file tool's path in B's own folder; one in the workspace is no place.
        let placed = file_tool(&lazy, &f.a_task, None, &format!("{b}/a.txt")).unwrap();
        assert_eq!(
            placed.at,
            PlaceRef {
                project: "B".into(),
                checkout: Checkout::Folder
            }
        );
        assert!(file_tool(
            &lazy,
            &f.a_task,
            None,
            f.a_task.join("a.txt").to_str().unwrap()
        )
        .is_none());
        // A shell command reading a workspace file and B's (by a relative path too).
        // A shell looks only in projects' own folders and Noon's task workspaces,
        // never in another worktree elsewhere (`b-tree`).
        let quote = |s: &str| format!("'{}'", s.replace('\'', "'\\''"));
        let b_file = quote(&format!("{b}/a.txt"));
        let command = format!("cat a.txt {b_file} ../b/a.txt ../b-tree/a.txt");
        let (inside, places) = shell_reads(&lazy, &command, Some(&f.a_task), &f.a_task);
        assert_eq!(inside.len(), 1);
        assert_eq!(
            places
                .iter()
                .map(|(_, p)| p.at.checkout)
                .collect::<Vec<_>>(),
            [Checkout::Folder]
        );
        // A redirect into B's folder is an edit there; one into a loose folder is nothing.
        let loose_file = quote(f.loose.join("l.txt").to_str().unwrap());
        let written = shell_writes(
            &lazy,
            &format!("echo x > {b_file}; echo y > {loose_file}"),
            Some(&f.a_task),
            &f.a_task,
        );
        assert_eq!(written.len(), 1);
        assert_eq!(written[0].at.project, "B");
        // A patch's relative path joins the payload's folder; an absolute one stays.
        let patch = format!(
            "*** Begin Patch\n*** Update File: ../b-tree/a.txt\n@@\n-a\n+b\n*** Update File: {b}/a.txt\n@@\n-a\n+b\n*** Update File: a.txt\n*** End Patch"
        );
        let patched = patched(&lazy, &patch, Some(&f.a_task), &f.a_task);
        assert_eq!(
            patched
                .iter()
                .map(|p| (p.at.project.as_str(), p.at.checkout))
                .collect::<Vec<_>>(),
            [("B", Checkout::Other), ("B", Checkout::Folder)]
        );
        // Nothing outside the workspace reads the projects when no path leaves it.
        let untouched = Lazy::default();
        let (inside, places) = shell_reads(&untouched, "cat a.txt", Some(&f.a_task), &f.a_task);
        assert_eq!((inside.len(), places.len()), (1, 0));
        assert!(
            untouched.0.get().is_none(),
            "the database was read for a workspace path"
        );
        assert!(file_tool(&untouched, &f.a_task, Some(&f.a_task), "a.txt").is_none());
        assert!(untouched.0.get().is_none());
    }
}
