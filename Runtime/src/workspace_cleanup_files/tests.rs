use super::*;
use std::{fs, os::unix::fs::symlink, time::Duration};
fn fixture() -> (tempfile::TempDir, PathBuf) {
    let t = tempfile::tempdir().unwrap();
    let p = t.path().canonicalize().unwrap().join("workspace");
    fs::create_dir(&p).unwrap();
    fs::create_dir(p.join("src")).unwrap();
    fs::write(p.join("src/code"), b"saved code").unwrap();
    fs::write(p.join(".git"), b"original admin pointer").unwrap();
    (t, p)
}
/// As a removal does, once its folder is renamed away.
fn remove(p: &Path) -> Result<()> {
    let deadline = Instant::now() + Duration::from_secs(5);
    remove_discarded(p.parent().unwrap(), p.file_name().unwrap(), p, deadline).map(|_| ())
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
    symlink(&outside, p.join("folder-link")).unwrap();
    symlink("nowhere", p.join("dangling")).unwrap();
    remove(&p).unwrap();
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
    remove(&p).unwrap();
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
        assert!(remove(&p).is_err());
        assert_eq!(
            fs::read(p.join("vendor/tree/work")).unwrap(),
            b"uncommitted"
        );
    }
}
