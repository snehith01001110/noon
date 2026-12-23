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
    let deadline = Instant::now() + Duration::from_secs(20);
    remove_discarded(p.parent().unwrap(), p.file_name().unwrap(), deadline)
}
#[test]
fn folders_go_whole_without_following_links() {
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
    for (folder, mode) in [("readonly", 0o500), ("closed", 0o000)] {
        fs::create_dir(build.join(folder)).unwrap();
        fs::write(build.join(folder).join("file"), b"x").unwrap();
        fs::set_permissions(build.join(folder), fs::Permissions::from_mode(mode)).unwrap();
    }
    symlink(&outside, p.join("folder-link")).unwrap();
    symlink("nowhere", p.join("dangling")).unwrap();
    // Repositories of their own, and worktrees, go with it.
    fs::create_dir_all(p.join("vendor/lib/.git/objects")).unwrap();
    fs::create_dir_all(p.join("vendor/tree")).unwrap();
    fs::write(p.join("vendor/tree/.git"), "gitdir: /elsewhere\n").unwrap();
    remove(&p).unwrap();
    assert!(!p.exists());
    assert_eq!(fs::read(outside.join("keep")).unwrap(), b"keep");
}

#[test]
fn a_very_deep_folder_goes_too() {
    let (_t, p) = fixture();
    let mut dir = directory(&p).unwrap();
    // Longer than any path that can be named at once.
    for _ in 0..450 {
        let made = unsafe { libc::mkdirat(dir.as_raw_fd(), c"nested".as_ptr(), 0o700) };
        assert_eq!(made, 0);
        dir = open_at(&dir, OsStr::new("nested"), true).unwrap();
    }
    drop(dir);
    remove(&p).unwrap();
    assert!(!p.exists());
}

#[test]
fn a_folder_is_measured_with_hard_links_once() {
    let (_t, p) = fixture();
    let deadline = Instant::now() + Duration::from_secs(5);
    let before = measure(&p, deadline).unwrap();
    assert_eq!(before.entries, 3);
    fs::write(p.join("big"), vec![7; 1 << 20]).unwrap();
    fs::hard_link(p.join("big"), p.join("again")).unwrap();
    let after = measure(&p, deadline).unwrap();
    assert_eq!(after.entries, 5);
    let added = after.bytes - before.bytes;
    assert!((1 << 20..3 << 19).contains(&added), "{added}");
}
