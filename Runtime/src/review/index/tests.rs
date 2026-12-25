//! What Changes lists, and that listing it leaves the workspace's index alone.
use crate::review::single::tests::{git, Fixture};
use std::path::PathBuf;
use std::time::{Duration, SystemTime};

fn index_of(f: &Fixture) -> PathBuf {
    PathBuf::from(git(&f.task, &["rev-parse", "--absolute-git-dir"])).join("index")
}

/// Written again as it was: only its time differs (Git's index keeps seconds).
fn touch(f: &Fixture, file: &str) {
    std::fs::File::options()
        .write(true)
        .open(f.task.join(file))
        .unwrap()
        .set_modified(SystemTime::now() - Duration::from_secs(60))
        .unwrap();
}

fn listed(f: &Fixture) -> Vec<(String, Option<String>)> {
    f.review()
        .unwrap()
        .files()
        .unwrap()
        .into_iter()
        .map(|file| (file.path, file.worktree_status))
        .collect()
}

fn one(path: &str) -> Vec<(String, Option<String>)> {
    vec![(path.to_owned(), Some("M".to_owned()))]
}

#[test]
fn the_list_and_a_patch_leave_the_tasks_index_and_its_lock_alone() {
    let f = Fixture::new();
    let ran = f.root.parent().unwrap().join("ran");
    f.write("picture.bin", b"a\0b");
    git(&f.task, &["add", "-A"]);
    git(&f.task, &["commit", "-qm", "a picture"]);
    let clean = format!("sh -c 'touch {}; cat'", ran.display());
    git(&f.root, &["config", "filter.a=b.clean", &clean]);
    git(&f.root, &["config", "filter.a=b.required", "true"]);
    std::fs::write(f.root.join(".git/info/attributes"), "same.ts filter=a=b\n").unwrap();
    let index = index_of(&f);
    let before = std::fs::read(&index).unwrap();
    for file in ["src/old.ts", "same.ts", "picture.bin"] {
        touch(&f, file);
    }
    f.write("src/a.ts", "ONE\ntwo\nthree\n");
    // An agent's `git add` under way: neither waited for nor disturbed.
    let lock = index.with_extension("lock");
    std::fs::write(&lock, "the agent's").unwrap();
    let review = f.review().unwrap();
    let files = review.files().unwrap();
    let names: Vec<_> = files.iter().map(|file| file.path.as_str()).collect();
    assert_eq!(names, ["picture.bin", "src/a.ts"]);
    // Committed, then written again as it was: listed by its commit alone.
    assert_eq!(files[0].worktree_status, None);
    let patch = review.patch(&files[1].id).unwrap()["patch"].to_string();
    assert!(patch.contains("+ONE"), "{patch}");
    assert_eq!(std::fs::read(&lock).unwrap(), b"the agent's");
    std::fs::remove_file(&lock).unwrap();
    assert_eq!(names.len(), listed(&f).len());
    assert!(
        std::fs::read(&index).unwrap() == before,
        "the index was written"
    );
    assert!(!ran.exists(), "a filter ran");
}

/// Git trusts a file's time only when the index is newer: the copy keeps the time.
#[test]
fn an_edit_as_old_as_the_index_is_listed() {
    let f = Fixture::new();
    // Otherwise the inode's change time gives the edit away.
    git(&f.root, &["config", "core.trustctime", "false"]);
    let (index, file) = (index_of(&f), f.task.join("same.ts"));
    let moment = SystemTime::now() - Duration::from_secs(30);
    let set = |path: &PathBuf| {
        std::fs::File::options()
            .write(true)
            .open(path)
            .unwrap()
            .set_modified(moment)
            .unwrap()
    };
    set(&file);
    git(&f.task, &["add", "same.ts"]);
    git(&f.task, &["update-index", "--refresh"]);
    set(&index);
    std::fs::write(&file, "SAME\n").unwrap();
    set(&file);
    assert_eq!(listed(&f), one("same.ts"));
}

#[test]
fn a_split_index_and_a_copy_that_goes_with_the_review() {
    let f = Fixture::new();
    git(&f.task, &["update-index", "--split-index"]);
    let folder = index_of(&f).parent().unwrap().to_path_buf();
    let shared = || {
        std::fs::read_dir(&folder)
            .unwrap()
            .filter(|e| {
                let name = e.as_ref().unwrap().file_name();
                name.to_string_lossy().starts_with("sharedindex")
            })
            .count()
    };
    assert_eq!(shared(), 1);
    touch(&f, "src/old.ts");
    f.write("src/a.ts", "ONE\n");
    let review = f.review().unwrap();
    assert_eq!(review.files().unwrap().len(), 1);
    assert_eq!(shared(), 1);
    let copy = review.index().unwrap().0.as_ref().unwrap().1.clone();
    assert!(copy.exists());
    drop(review);
    assert!(!copy.parent().unwrap().exists());
}
