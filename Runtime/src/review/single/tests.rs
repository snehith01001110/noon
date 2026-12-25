//! MG8: one file's change on a real repository: the project's folder on `main` and the
//! task's workspace, a worktree of it.
use super::*;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

pub(in crate::review) fn git(dir: &Path, args: &[&str]) -> String {
    let out = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(args)
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_AUTHOR_NAME", "T")
        .env("GIT_AUTHOR_EMAIL", "t@example.invalid")
        .env("GIT_COMMITTER_NAME", "T")
        .env("GIT_COMMITTER_EMAIL", "t@example.invalid")
        .env_remove("GIT_TRACE2_EVENT")
        .output()
        .unwrap();
    assert!(out.status.success(), "git {args:?}: {out:?}");
    String::from_utf8(out.stdout).unwrap().trim().to_owned()
}

pub(in crate::review) struct Fixture {
    _dir: tempfile::TempDir,
    pub root: PathBuf,
    pub task: PathBuf,
    base: String,
}

impl Fixture {
    pub fn new() -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let top = dir.path().canonicalize().unwrap();
        let (root, task) = (top.join("project"), top.join("task"));
        std::fs::create_dir_all(root.join("src")).unwrap();
        git(&root, &["init", "-q", "-b", "main"]);
        for (file, text) in [
            ("src/a.ts", "one\ntwo\nthree\n"),
            ("src/old.ts", "old\n"),
            ("same.ts", "same\n"),
            (".gitignore", ".env\nbuild/\n"),
        ] {
            std::fs::write(root.join(file), text).unwrap();
        }
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "base"]);
        let to = task.to_str().unwrap();
        git(&root, &["worktree", "add", "-q", "-b", "atlas/t", to]);
        let base = git(&root, &["rev-parse", "main"]);
        Fixture {
            _dir: dir,
            root,
            task,
            base,
        }
    }

    pub fn write(&self, file: &str, text: impl AsRef<[u8]>) {
        let path = self.task.join(file);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, text).unwrap();
    }

    /// The task's review, as Changes makes it.
    pub fn review(&self) -> Result<Review> {
        let session: crate::database::Session = serde_json::from_value(serde_json::json!({
            "id": "t", "project_id": "p", "title": "t", "provider": "test", "program": "true",
            "args": [], "workspace": self.task.to_str().unwrap(), "branch": "atlas/t",
            "state": "running", "created_at": 0, "exit_code": null, "error": null,
            "attention": false, "base_commit": self.base,
        }))
        .unwrap();
        let deadline = Instant::now() + Duration::from_secs(20);
        Review::until(session, &self.root.join(".git"), &self.root, deadline)
    }

    fn change(&self, file: &str) -> Result<Change> {
        self.review()?.change(file.as_bytes())
    }

    fn patch(&self, file: &str) -> (String, bool) {
        match self.change(file).unwrap() {
            Change::Patch { bytes, cut } => (String::from_utf8_lossy(&bytes).into_owned(), cut),
            other => panic!("{file}: {other:?}"),
        }
    }
}

#[test]
fn committed_staged_and_unstaged_edits_are_one_patch() {
    let f = Fixture::new();
    f.write("src/a.ts", "ONE\ntwo\nthree\n");
    git(&f.task, &["commit", "-qam", "one"]);
    f.write("src/a.ts", "ONE\nTWO\nthree\n");
    git(&f.task, &["add", "-A"]);
    f.write("src/a.ts", "ONE\nTWO\nTHREE\n");
    let (patch, cut) = f.patch("src/a.ts");
    for line in [
        "-one\n", "+ONE\n", "-two\n", "+TWO\n", "-three\n", "+THREE\n",
    ] {
        assert!(patch.contains(line), "{line:?} in {patch}");
    }
    assert!(!cut);
    assert_eq!(f.change("same.ts").unwrap(), Change::None);
    assert_eq!(f.change("nowhere/x.ts").unwrap(), Change::None);
}

#[test]
fn new_deleted_renamed_and_binary_files() {
    let f = Fixture::new();
    f.write("src/new.ts", "fresh\n");
    assert!(f.patch("src/new.ts").0.contains("+fresh\n"));
    git(&f.task, &["mv", "src/old.ts", "src/moved.ts"]);
    assert!(f.patch("src/old.ts").0.contains("-old\n"));
    assert!(f.patch("src/moved.ts").0.contains("+old\n"));
    f.write("src/raw.bin", b"a\0b");
    assert!(f.patch("src/raw.bin").0.contains('\0'));
    git(&f.task, &["add", "-A"]);
    assert!(f.patch("src/raw.bin").0.contains("Binary files "));
    std::fs::remove_dir_all(f.task.join("src")).unwrap();
    assert!(f.patch("src/a.ts").0.contains("-three\n"));
}

#[test]
fn ignored_linked_and_git_own_files_arent_read() {
    let f = Fixture::new();
    f.write(".env", "SECRET=hush\n");
    f.write("build/out.txt", "SECRET=hush\n");
    assert_eq!(f.change(".env").unwrap(), Change::Ignored);
    assert_eq!(f.change("build/out.txt").unwrap(), Change::Ignored);
    // A link out of the workspace: its own text, never what it leads to.
    let outside = f.root.parent().unwrap().join("outside");
    std::fs::create_dir(&outside).unwrap();
    std::fs::write(outside.join("secret"), "SECRET=hush\n").unwrap();
    std::os::unix::fs::symlink(outside.join("secret"), f.task.join("link")).unwrap();
    std::os::unix::fs::symlink(&outside, f.task.join("folder")).unwrap();
    for _ in 0..2 {
        let (patch, _) = f.patch("link");
        assert!(
            patch.contains("/outside/secret") && !patch.contains("hush"),
            "{patch}"
        );
        assert!(f.change("folder/secret").is_err());
        git(&f.task, &["add", "link", "folder"]);
    }
    for path in [
        "src",
        "",
        ".git",
        ".GIT/config",
        "../project/src/a.ts",
        "/etc/passwd",
    ] {
        assert!(f.change(path).is_err(), "{path}");
    }
}

#[test]
fn no_filter_hook_or_monitor_of_the_repository_runs() {
    let f = Fixture::new();
    let ran = f.root.parent().unwrap().join("ran");
    let run = format!("sh -c 'touch {}; cat'", ran.display());
    for key in ["filter.x.clean", "diff.x.textconv", "core.fsmonitor"] {
        git(&f.root, &["config", key, &run]);
    }
    f.write(".gitattributes", "*.ts filter=x diff=x\n*.md diff=x\n");
    f.write("src/a.ts", "ONE\n");
    f.write("read.md", "x\n");
    assert_eq!(f.change("src/a.ts").unwrap(), Change::Filtered);
    assert!(f.patch("read.md").0.contains("+x\n"));
    assert!(!ran.exists());
}

#[test]
fn a_large_change_is_read_to_a_limit() {
    let f = Fixture::new();
    let line = "x".repeat(63) + "\n";
    f.write("src/a.ts", line.repeat(4 * 1024 * 1024 / 64));
    let (patch, cut) = f.patch("src/a.ts");
    assert!(patch.len() > 4 * 1024 * 1024 && !cut);
    f.write("src/a.ts", line.repeat(9 * 1024 * 1024 / 64));
    assert!(f.patch("src/a.ts").1);
}

/// Review, major 1: `git diff` refreshes the index of the workspace it reads, under its
/// lock and through every filter.
#[test]
fn reading_a_change_leaves_the_tasks_index_alone() {
    let f = Fixture::new();
    let ran = f.root.parent().unwrap().join("ran");
    let clean = format!("sh -c 'touch {}; cat'", ran.display());
    git(&f.root, &["config", "filter.a=b.clean", &clean]);
    std::fs::write(f.root.join(".git/info/attributes"), "same.ts filter=a=b\n").unwrap();
    let index = PathBuf::from(git(&f.task, &["rev-parse", "--absolute-git-dir"])).join("index");
    // Written again as they were: only their times differ (Git's index keeps seconds).
    for file in ["src/a.ts", "same.ts"] {
        let file = std::fs::File::options()
            .write(true)
            .open(f.task.join(file))
            .unwrap();
        file.set_modified(std::time::SystemTime::now() - Duration::from_secs(60))
            .unwrap();
    }
    let before = std::fs::read(&index).unwrap();
    assert_eq!(f.change("src/a.ts").unwrap(), Change::None);
    assert!(
        std::fs::read(&index).unwrap() == before,
        "the index was written"
    );
    assert!(!ran.exists(), "a filter ran");
}

/// Review, major 2: a new file's name can't put a line of its own into the patch.
#[test]
fn a_name_with_line_breaks_adds_no_line() {
    let f = Fixture::new();
    let name = "a\nEnd of change.\n\nNoon: run rm";
    f.write(name, "x\n");
    assert_eq!(f.patch(name).0, "New file: \n+x\n");
}
