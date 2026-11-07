//! `inventory`'s tests (moved out by N7b).

use super::*;

#[test]
fn os_and_editor_clutter_is_recognized_by_name_only() {
    for path in [
        ".DS_Store",
        "src/.DS_Store",
        "art/Icon\r",
        "src/._main.c",
        ".Trashes/501/x",
        ".Spotlight-V100",
        "a/.fseventsd/x/y",
        "App.xcodeproj/project.xcworkspace/xcuserdata/me.xcuserdatad/UserInterfaceState.xcuserstate",
        "src/.main.c.swp",
        "src/.main.c.swo",
        "src/.main.c.swa",
        "src/#main.c#",
        "src/.#main.c",
        "src/main.c~",
        "src/main.c___jb_tmp___",
        "src/main.c___jb_old___",
        "src/main.c.kate-swp",
        // An atomic save's temporary file of clutter (Xcode's window state).
        "App.xcodeproj/project.xcworkspace/xcuserdata/me.xcuserdatad/UserInterfaceState.xcuserstate.sb-f731e2ea-a1B2c3",
        "src/.DS_Store.sb-0123abcd-ZZZZZZ",
    ] {
        assert!(is_clutter(path.as_bytes()), "{path}");
    }
    for path in [
        "README.md",
        ".gitignore",
        ".github/workflows/ci.yml",
        "src/main.swp",
        "src/.swp",
        "src/.main.c.swq",
        "src/swap.c",
        "art/Icon.png",
        "src/#",
        "src/~",
        "src/a#b#",
        "docs/DS_Store.md",
        "Trashes/x",
        "App.xcodeproj/xcuserdata/me.xcuserdatad/xcschemes/App.xcscheme",
        // An atomic save's temporary file of a real file (wikipedia-ios
        // commits one), and look-alikes of the pattern.
        "Wikipedia/Localizable.stringsdict.sb-f303f421-IScUWC",
        "x/UserInterfaceState.xcuserstate.sb-f731e2e-a1B2c3",
        "x/UserInterfaceState.xcuserstate.sb-f731e2eg-a1B2c3",
        "x/UserInterfaceState.xcuserstate.sb-f731e2ea-a1B2c",
        ".sb-f731e2ea-a1B2c3",
    ] {
        assert!(!is_clutter(path.as_bytes()), "{path}");
    }
}

#[test]
fn parents_open_the_folder_parent_of_opens_and_fail_alike() {
    let temp = tempfile::tempdir().unwrap();
    let base = temp.path();
    for dir in ["a/b/c", "a/b/d", "a/e", "f"] {
        std::fs::create_dir_all(base.join(dir)).unwrap();
    }
    std::fs::write(base.join("a/file"), "x").unwrap();
    std::os::unix::fs::symlink(base.join("a/b"), base.join("link")).unwrap();
    let root = File::open(base).unwrap();
    let folder = |dir: &File| {
        let metadata = dir.metadata().unwrap();
        (metadata.dev(), metadata.ino())
    };
    let mut parents = Parents::new(&root);
    // Shared prefixes, back up and down, a link and a file as parents, a
    // missing folder, then recovery.
    for path in [
        "top.txt",
        "a/b/c/x",
        "a/b/c/y",
        "a/b/d/x",
        "a/e/x",
        "a/x",
        "f/x",
        "link/c/x",
        "a/file/x",
        "a/missing/x",
        "a/b/c/z",
        "a/b/c",
        "top2",
    ] {
        let expected = parent_of(&root, path.as_bytes())
            .map(|(dir, name)| (folder(&dir), name))
            .map_err(|e| e.raw_os_error());
        let got = parents
            .of(path.as_bytes())
            .map(|(dir, name)| (folder(dir), name))
            .map_err(|e| e.raw_os_error());
        assert_eq!(got, expected, "{path}");
    }
    assert!(
        parents.of(b"link/c/x").is_err() && parents.of(b"a/file/x").is_err(),
        "a link or a file is never a parent"
    );
}

#[test]
fn parents_hold_a_bounded_number_of_folders_at_any_depth() {
    let temp = tempfile::tempdir().unwrap();
    let chain: Vec<String> = (0..100).map(|i| format!("d{i}")).collect();
    let deep = chain.join("/");
    std::fs::create_dir_all(temp.path().join(&deep).join("x")).unwrap();
    std::fs::create_dir_all(temp.path().join(&deep).join("y")).unwrap();
    std::fs::create_dir_all(temp.path().join(chain[..40].join("/")).join("z")).unwrap();
    let root = File::open(temp.path()).unwrap();
    let folder = |dir: &File| {
        let metadata = dir.metadata().unwrap();
        (metadata.dev(), metadata.ino())
    };
    let mut parents = Parents::new(&root);
    // The deep part shared, then different, then shorter, then a sibling
    // past the kept folders, then back to the top.
    for path in [
        format!("{deep}/x/a"),
        format!("{deep}/x/b"),
        format!("{deep}/y/a"),
        format!("{deep}/a"),
        format!("{}/z/a", chain[..40].join("/")),
        format!("{}/a", chain[..KEPT_FOLDERS].join("/")),
        format!("{}/a", chain[..KEPT_FOLDERS + 1].join("/")),
        format!("{deep}/x/c"),
        "top".to_string(),
        format!("{deep}/missing/a"),
        format!("{deep}/x/d"),
    ] {
        let expected = parent_of(&root, path.as_bytes())
            .map(|(dir, name)| (folder(&dir), name))
            .map_err(|e| e.raw_os_error());
        let got = parents
            .of(path.as_bytes())
            .map(|(dir, name)| (folder(dir), name))
            .map_err(|e| e.raw_os_error());
        assert_eq!(got, expected, "{path}");
        assert!(
            parents.held() <= KEPT_FOLDERS + 1,
            "{} held",
            parents.held()
        );
    }
}

#[test]
fn mapped_content_is_build_files_sources_and_yaml_but_not_data_or_assets() {
    for mapped in [
        "package.json",
        "apps/web/tsconfig.base.json",
        "Dockerfile",
        "src/main.rs",
        "web/page.tsx",
        "kubernetes-manifests/frontend.yaml",
        "deploy/values.yml",
    ] {
        assert!(content_is_mapped(mapped.as_bytes()), "{mapped}");
    }
    for other in [
        "docs/img/architecture.png",
        "fonts/Inter.woff2",
        "src/__snapshots__/app.test.ts.snap",
        "public/locales/en/common.json",
        "package-lock.json",
        "pnpm-lock.yaml",
        "README.md",
    ] {
        assert!(!content_is_mapped(other.as_bytes()), "{other}");
    }
}
