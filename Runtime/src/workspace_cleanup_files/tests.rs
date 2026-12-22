use super::*;
use std::{os::unix::fs::symlink, time::Duration};
fn fixture() -> (tempfile::TempDir, PathBuf) {
    let t = tempfile::tempdir().unwrap();
    let p = t.path().canonicalize().unwrap().join("workspace");
    fs::create_dir(&p).unwrap();
    fs::create_dir(p.join("src")).unwrap();
    fs::write(p.join("src/code"), b"saved code").unwrap();
    fs::write(p.join(".git"), b"original admin pointer").unwrap();
    (t, p)
}
fn tree(p: &Path) -> Tree {
    Tree::capture(p, Instant::now() + Duration::from_secs(5), BTreeSet::new()).unwrap()
}
#[test]
fn disposable_folders_go_whole_without_following_links_or_crossing_into_repositories() {
    use std::os::unix::fs::PermissionsExt;
    let (_t, p) = fixture();
    let outside = p.with_file_name("outside");
    fs::create_dir(&outside).unwrap();
    fs::write(outside.join("keep"), b"keep").unwrap();
    let build = p.join("src/build");
    fs::create_dir_all(build.join("deep/er")).unwrap();
    fs::write(build.join("deep/er/out.o"), b"object").unwrap();
    symlink(&outside, build.join("link")).unwrap();
    fs::hard_link(outside.join("keep"), build.join("hard")).unwrap();
    fs::create_dir(build.join("readonly")).unwrap();
    fs::write(build.join("readonly/file"), b"x").unwrap();
    fs::set_permissions(build.join("readonly"), fs::Permissions::from_mode(0o500)).unwrap();
    fs::write(p.join(".DS_Store"), b"finder").unwrap();
    let usage = measure(
        &build,
        Path::new("src/build"),
        Instant::now() + Duration::from_secs(5),
        true,
    )
    .unwrap();
    assert_eq!(usage.entries, 7);
    let a = Tree::capture(
        &p,
        Instant::now() + Duration::from_secs(5),
        BTreeSet::from([PathBuf::from("src/build"), PathBuf::from(".DS_Store")]),
    )
    .unwrap();
    a.remove(|_| Ok(())).unwrap();
    assert!(!p.exists());
    assert_eq!(fs::read(outside.join("keep")).unwrap(), b"keep");

    // WL2: repositories of their own go with the ignored folder holding them.
    let (_t, p) = fixture();
    let deadline = Instant::now() + Duration::from_secs(5);
    for clone in ["vendor/lib", "vendor/.build/checkouts/pkg"] {
        fs::create_dir_all(p.join(clone).join(".git/objects")).unwrap();
    }
    // And a worktree of one of them, absolute or relative.
    for (folder, named) in [
        (
            "vendor/tree",
            p.join("vendor/lib/.git/worktrees/tree")
                .display()
                .to_string(),
        ),
        ("vendor/near", "../lib/.git/worktrees/near".into()),
    ] {
        fs::create_dir_all(p.join(folder)).unwrap();
        fs::write(p.join(folder).join(".git"), format!("gitdir: {named}\n")).unwrap();
    }
    measure(&p.join("vendor"), Path::new("vendor"), deadline, true).unwrap();
    let a = Tree::capture(&p, deadline, BTreeSet::from([PathBuf::from("vendor")])).unwrap();
    a.remove(|_| Ok(())).unwrap();
    assert!(!p.exists());
}

#[test]
fn an_outside_repositorys_worktree_in_an_ignored_folder_is_never_deleted() {
    for named in ["/elsewhere/repo/.git/worktrees/tree", "../../../repo/.git"] {
        let (_t, p) = fixture();
        fs::create_dir_all(p.join("vendor/tree")).unwrap();
        fs::write(p.join("vendor/tree/work"), b"uncommitted").unwrap();
        fs::write(
            p.join("vendor/tree/.git"),
            format!("gitdir: {named}\n").as_bytes(),
        )
        .unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        let refused = measure(&p.join("vendor"), Path::new("vendor"), deadline, true).unwrap_err();
        assert!(
            refused.downcast_ref::<Uncleanable>().is_some(),
            "{refused:#}"
        );
        // Also when it appears after the check: its files stay.
        let a = Tree::capture(&p, deadline, BTreeSet::from([PathBuf::from("vendor")])).unwrap();
        assert!(a.remove(|_| Ok(())).is_err());
        assert_eq!(
            fs::read(p.join("vendor/tree/work")).unwrap(),
            b"uncommitted"
        );
    }
}

#[test]
fn a_tracked_link_is_removed_itself_and_a_changed_one_kept() {
    let (_t, p) = fixture();
    let outside = p.with_file_name("outside");
    fs::create_dir(&outside).unwrap();
    fs::write(outside.join("keep"), b"keep").unwrap();
    symlink(&outside, p.join("folder-link")).unwrap();
    symlink(outside.join("keep"), p.join("src/file-link")).unwrap();
    symlink("nowhere", p.join("dangling")).unwrap();
    // Pointed elsewhere after the check: everything stays.
    let a = tree(&p);
    fs::remove_file(p.join("dangling")).unwrap();
    symlink("elsewhere", p.join("dangling")).unwrap();
    assert!(a.remove(|_| Ok(())).is_err());
    assert!(p.join("src/file-link").is_symlink());
    tree(&p).remove(|_| Ok(())).unwrap();
    assert!(!p.exists());
    assert_eq!(fs::read(outside.join("keep")).unwrap(), b"keep");
}

#[test]
fn replaced_disposable_entry_is_retained() {
    let (_t, p) = fixture();
    fs::create_dir(p.join("build")).unwrap();
    let a = Tree::capture(
        &p,
        Instant::now() + Duration::from_secs(5),
        BTreeSet::from([PathBuf::from("build")]),
    )
    .unwrap();
    fs::rename(p.join("build"), p.with_file_name("moved")).unwrap();
    fs::create_dir(p.join("build")).unwrap();
    fs::write(p.join("build/new"), b"keep").unwrap();
    assert!(a.remove(|_| Ok(())).is_err());
    assert_eq!(fs::read(p.join("build/new")).unwrap(), b"keep");
}

#[test]
fn fixed_manifest_removes_only_original_files_and_root() {
    let (_t, p) = fixture();
    let parent = p.parent().unwrap();
    fs::write(parent.join("source-sentinel"), b"source").unwrap();
    let a = tree(&p);
    assert_eq!(a.digest().unwrap().len(), 64);
    assert_eq!(a.remove(|_| Ok(())).unwrap(), 32);
    assert!(!p.exists());
    assert_eq!(fs::read(parent.join("source-sentinel")).unwrap(), b"source");
}
#[test]
fn late_ignored_file_refuses_and_retains_it() {
    let (_t, p) = fixture();
    let a = tree(&p);
    fs::write(p.join(".DS_Store"), b"unsaved").unwrap();
    assert!(a.remove(|_| Ok(())).is_err());
    assert_eq!(fs::read(p.join("src/code")).unwrap(), b"saved code");
    assert_eq!(fs::read(p.join(".DS_Store")).unwrap(), b"unsaved");
}
#[test]
fn edited_same_size_file_refuses_without_deleting_originals() {
    let (_t, p) = fixture();
    let a = tree(&p);
    fs::write(p.join("src/code"), b"newer code").unwrap();
    assert!(a.remove(|_| Ok(())).is_err());
    assert_eq!(fs::read(p.join("src/code")).unwrap(), b"newer code");
    assert!(p.join(".git").exists());
}
#[test]
fn replacement_root_symlink_and_hardlink_refuse_without_external_effects() {
    for kind in [0, 1, 2] {
        let (_t, p) = fixture();
        let a = tree(&p);
        let external = p.with_file_name("external");
        fs::create_dir(&external).unwrap();
        fs::write(external.join("sentinel"), b"keep").unwrap();
        if kind == 0 {
            fs::rename(&p, p.with_file_name("old")).unwrap();
            fs::create_dir(&p).unwrap();
            fs::write(p.join("new"), b"keep").unwrap();
        } else {
            fs::remove_file(p.join("src/code")).unwrap();
            if kind == 1 {
                symlink(external.join("sentinel"), p.join("src/code")).unwrap();
            } else {
                fs::hard_link(external.join("sentinel"), p.join("src/code")).unwrap();
            }
        }
        assert!(a.remove(|_| Ok(())).is_err());
        assert_eq!(fs::read(external.join("sentinel")).unwrap(), b"keep");
        assert!(p.exists());
    }
}
#[test]
fn admission_rejects_symlink_ancestor_and_special_file() {
    let (_t, p) = fixture();
    let alias = p.with_file_name("alias");
    symlink(&p, &alias).unwrap();
    assert!(Tree::capture(
        &alias,
        Instant::now() + Duration::from_secs(5),
        BTreeSet::new()
    )
    .is_err());
    let fifo = name(p.join("fifo").as_os_str()).unwrap();
    assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
    assert!(Tree::capture(&p, Instant::now() + Duration::from_secs(5), BTreeSet::new()).is_err());
}
#[test]
fn changed_nested_directory_never_follows_replacement() {
    let (_t, p) = fixture();
    let a = tree(&p);
    let old = p.join("old-src");
    fs::rename(p.join("src"), &old).unwrap();
    fs::create_dir(p.join("src")).unwrap();
    fs::write(p.join("src/code"), b"replacement").unwrap();
    assert!(a.remove(|_| Ok(())).is_err());
    assert_eq!(fs::read(old.join("code")).unwrap(), b"saved code");
    assert_eq!(fs::read(p.join("src/code")).unwrap(), b"replacement");
}
#[test]
fn interruption_and_late_entry_during_effect_leave_remaining_files() {
    let (_t, p) = fixture();
    let a = tree(&p);
    assert!(a
        .remove_with(
            |_| Ok(()),
            |path| {
                if path == Path::new("src") {
                    fs::write(p.join("src/late"), b"keep")?;
                }
                Ok(())
            }
        )
        .is_err());
    assert_eq!(fs::read(p.join("src/late")).unwrap(), b"keep");
    assert!(p.join(".git").exists());
    let (_t, p) = fixture();
    let a = tree(&p);
    assert!(a.remove_with(|_| Ok(()), |_| bail!("cancelled")).is_err());
    assert!(p.join("src/code").exists());
}
#[test]
fn intermediate_parent_replacement_during_validator_refuses_before_unlink() {
    let (_t, p) = fixture();
    let a = tree(&p);
    let calls = std::cell::Cell::new(0);
    assert!(a
        .remove(|_| {
            let n = calls.get();
            calls.set(n + 1);
            if n == 1 {
                fs::rename(p.join("src"), p.with_file_name("moved-src"))?;
                fs::create_dir(p.join("src"))?;
                fs::write(p.join("src/code"), b"replacement")?;
            }
            Ok(())
        })
        .is_err());
    assert_eq!(
        fs::read(p.with_file_name("moved-src").join("code")).unwrap(),
        b"saved code"
    );
    assert_eq!(fs::read(p.join("src/code")).unwrap(), b"replacement");
    assert!(p.join(".git").exists());
}
#[test]
fn restore_writes_only_absent_files_never_through_links_and_resumes_its_own_leftover() {
    use std::os::unix::fs::PermissionsExt;
    let (t, p) = fixture();
    let root = DirectoryIdentity::capture(&p).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    let file = |path: &str, executable| TrackedFile {
        path: path.into(),
        executable,
        link: false,
        oid: "0".repeat(40),
    };
    let files = [
        file("src/code", false),
        file("new/deep/tool", true),
        file("linked/x", false),
    ];
    let outside = t.path().canonicalize().unwrap().join("outside");
    fs::create_dir(&outside).unwrap();
    symlink(&outside, p.join("linked")).unwrap();
    // A link where a folder belongs refuses before anything is written.
    assert!(absent_files(&root, &files, deadline)
        .unwrap_err()
        .to_string()
        .contains("linked"));
    fs::remove_file(p.join("linked")).unwrap();
    assert_eq!(absent_files(&root, &files, deadline).unwrap(), vec![1, 2]);
    // Present files are never replaced.
    assert!(!restore_file(&root, &files[0], b"other", "ab-12").unwrap());
    assert_eq!(fs::read(p.join("src/code")).unwrap(), b"saved code");
    // A temporary file an interrupted attempt left is rewritten, then renamed in.
    fs::create_dir_all(p.join("new/deep")).unwrap();
    fs::write(p.join("new/deep/.noon-restore-ab-12"), b"partial").unwrap();
    assert!(restore_file(&root, &files[1], b"#!/bin/sh\n", "ab-12").unwrap());
    let tool = p.join("new/deep/tool");
    assert_eq!(fs::read(&tool).unwrap(), b"#!/bin/sh\n");
    assert_eq!(
        fs::metadata(&tool).unwrap().permissions().mode() & 0o777,
        0o755
    );
    assert!(!p.join("new/deep/.noon-restore-ab-12").exists());
    assert!(restore_file(&root, &files[2], b"x", "ab-12").unwrap());
    assert!(absent_files(&root, &files, deadline).unwrap().is_empty());
    // WL2: a link is put back as a link, never over an existing path.
    let mut link = file("src/link", false);
    link.link = true;
    assert!(restore_file(&root, &link, b"../nowhere", "ab-12").unwrap());
    assert_eq!(
        fs::read_link(root.path.join("src/link")).unwrap(),
        Path::new("../nowhere")
    );
    assert!(!restore_file(&root, &link, b"other", "ab-12").unwrap());
    assert!(fs::read_dir(&outside).unwrap().next().is_none());
    // A link in place of a folder is never followed while writing.
    fs::remove_dir_all(p.join("linked")).unwrap();
    symlink(&outside, p.join("linked")).unwrap();
    assert!(restore_file(&root, &files[2], b"x", "ab-12").is_err());
    assert!(fs::read_dir(&outside).unwrap().next().is_none());
    // Another folder at the workspace's path refuses.
    fs::rename(&p, p.with_file_name("moved")).unwrap();
    fs::create_dir(&p).unwrap();
    assert!(restore_file(&root, &files[1], b"x", "ab-12").is_err());
    assert!(fs::read_dir(&p).unwrap().next().is_none());
}
