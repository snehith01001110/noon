use super::*;
use std::process::Command;

fn write(path: &Path, text: &str) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, text).unwrap();
}

fn git(repo: &Path, args: &[&str]) {
    let status = Command::new("git")
        .arg("-C")
        .arg(repo)
        .args(["-c", "user.email=t@example.invalid", "-c", "user.name=t"])
        .args(args)
        .status()
        .unwrap();
    assert!(status.success(), "git {args:?}");
}

fn names(found: &Found) -> Vec<(&str, &str)> {
    found
        .skills
        .iter()
        .map(|s| (s.name.as_str(), s.source))
        .collect()
}

fn later() -> Instant {
    Instant::now() + Duration::from_secs(10)
}

#[test]
fn front_matter_gives_name_description_and_hint_and_hidden_skills_stay_out() {
    let s = skill(
        b"---\nname: deploy\ndescription: |\n  Deploy the app\n  to production\nargument-hint: \"[env]\"\n---\nbody\n",
        "folder",
        Shape::Folder,
        "personal",
        "",
    )
    .unwrap();
    assert_eq!(
        s,
        Skill {
            name: "deploy".into(),
            description: "Deploy the app to production".into(),
            source: "personal",
            argument_hint: Some("[env]".into()),
        }
    );
    // The folder names a skill whose front matter doesn't; CRLF and a BOM read.
    let s = skill(
        "\u{feff}---\r\ndescription: x\r\n---\r\n".as_bytes(),
        "review",
        Shape::Folder,
        "project",
        "",
    )
    .unwrap();
    assert_eq!((s.name.as_str(), s.description.as_str()), ("review", "x"));
    assert!(skill(
        b"---\nuser-invocable: false\n---\n",
        "hidden",
        Shape::Folder,
        "personal",
        ""
    )
    .is_none());
    // A command is named by its file and, without front matter, described by its first line.
    let s = skill(
        b"\n  Summarise the diff\nmore\n",
        "summary",
        Shape::Command,
        "personal",
        "",
    )
    .unwrap();
    assert_eq!(
        (s.name.as_str(), s.description.as_str()),
        ("summary", "Summarise the diff")
    );
    // Names a task's text couldn't carry as typed are skipped; plugins are prefixed.
    assert!(skill(
        b"---\nname: two words\n---\n",
        "x",
        Shape::Folder,
        "personal",
        ""
    )
    .is_none());
    assert!(skill(
        b"---\nname: ../x\n---\n",
        "x",
        Shape::Folder,
        "personal",
        ""
    )
    .is_none());
    assert_eq!(
        skill(b"", "lint", Shape::Folder, "plugin", "tools:")
            .unwrap()
            .name,
        "tools:lint"
    );
    // Broken YAML still names the skill by its folder, undescribed.
    let s = skill(
        b"---\ndescription: [unclosed\n---\n",
        "odd",
        Shape::Folder,
        "personal",
        "",
    )
    .unwrap();
    assert_eq!((s.name.as_str(), s.description.as_str()), ("odd", ""));
}

#[test]
fn descriptions_are_one_clean_line_within_the_limit() {
    assert_eq!(clean("a\u{202e}b\tc\n\u{7}d", 300), "ab c d");
    let long = clean(&"word ".repeat(200), DESCRIPTION);
    assert!(
        long.chars().count() <= DESCRIPTION && long.ends_with('…'),
        "{long}"
    );
    assert_eq!(clean("abcdefghij", 5), "abcd…");
}

#[test]
fn claude_reads_the_users_then_the_committed_project_then_plugins() {
    let root = tempfile::tempdir().unwrap();
    let (repo, config) = (root.path().join("repo"), root.path().join("config"));
    fs::create_dir_all(&repo).unwrap();
    git(&repo, &["init", "-q", "-b", "main"]);
    write(
        &repo.join(".claude/skills/release/SKILL.md"),
        "---\ndescription: Committed\n---\n",
    );
    write(
        &repo.join(".claude/skills/shared/SKILL.md"),
        "---\ndescription: The project's\n---\n",
    );
    write(&repo.join(".claude/commands/fix.md"), "Fix an issue\n");
    write(
        &repo.join(".claude/skills/nested/deeper/SKILL.md"),
        "---\n---\n",
    );
    git(&repo, &["add", "."]);
    git(&repo, &["commit", "-qm", "skills"]);
    // Not committed, so not in a new task's workspace.
    write(&repo.join(".claude/skills/draft/SKILL.md"), "---\n---\n");
    write(
        &config.join("skills/shared/SKILL.md"),
        "---\ndescription: The user's\n---\n",
    );
    write(&config.join("skills/mine/SKILL.md"), "---\n---\n");
    let plugin = root.path().join("plugin");
    write(
        &plugin.join("skills/lint/SKILL.md"),
        "---\ndescription: Lints\n---\n",
    );
    write(
        &root.path().join("disabled/skills/off/SKILL.md"),
        "---\n---\n",
    );
    write(
        &config.join("plugins/installed_plugins.json"),
        &json!({"version": 2, "plugins": {
            "tools@market": [{"scope": "user", "installPath": plugin}],
            "off@market": [{"scope": "user", "installPath": root.path().join("disabled")}],
            "project-only@market": [{"scope": "project", "installPath": plugin}]}})
        .to_string(),
    );
    write(
        &config.join("settings.json"),
        r#"{"enabledPlugins": {"tools@market": true, "off@market": false, "project-only@market": true}}"#,
    );
    let found = claude(&repo, Some(&config), later()).unwrap();
    assert_eq!(
        names(&found),
        [
            ("mine", "personal"),
            ("shared", "personal"),
            ("fix", "project"),
            ("release", "project"),
            ("tools:lint", "plugin"),
        ]
    );
    let shared = found.skills.iter().find(|s| s.name == "shared").unwrap();
    assert_eq!(shared.description, "The user's");
    assert!(!found.truncated);
}

#[test]
fn codex_reads_the_project_the_user_and_the_system_and_links_are_followed() {
    let root = tempfile::tempdir().unwrap();
    let (repo, codex_home, home) = (
        root.path().join("repo"),
        root.path().join("codex"),
        root.path().join("home"),
    );
    fs::create_dir_all(&repo).unwrap();
    git(&repo, &["init", "-q", "-b", "main"]);
    write(
        &repo.join(".agents/skills/plan/SKILL.md"),
        "---\nname: plan\ndescription: Plans\n---\n",
    );
    // A committed link isn't followed out of the repository.
    std::os::unix::fs::symlink("/etc", repo.join(".agents/skills/escape")).unwrap();
    git(&repo, &["add", "."]);
    git(&repo, &["commit", "-qm", "skills"]);
    let elsewhere = root.path().join("elsewhere/linked");
    write(
        &elsewhere.join("SKILL.md"),
        "---\ndescription: Linked in\n---\n",
    );
    fs::create_dir_all(codex_home.join("skills")).unwrap();
    std::os::unix::fs::symlink(&elsewhere, codex_home.join("skills/linked")).unwrap();
    write(
        &codex_home.join("skills/.system/skill-creator/SKILL.md"),
        "---\nname: skill-creator\n---\n",
    );
    write(&home.join(".agents/skills/notes/SKILL.md"), "---\n---\n");
    let found = codex(&repo, Some(&codex_home), Some(&home), later()).unwrap();
    assert_eq!(
        names(&found),
        [
            ("plan", "project"),
            ("linked", "personal"),
            ("notes", "personal"),
            ("skill-creator", "system")
        ]
    );
}

#[test]
fn a_folder_that_isnt_a_repository_or_has_no_commit_lists_only_the_users() {
    let root = tempfile::tempdir().unwrap();
    let config = root.path().join("config");
    write(&config.join("skills/mine/SKILL.md"), "---\n---\n");
    let plain = root.path().join("plain");
    write(&plain.join(".claude/skills/loose/SKILL.md"), "---\n---\n");
    assert_eq!(
        names(&claude(&plain, Some(&config), later()).unwrap()),
        [("mine", "personal")]
    );
    let unborn = root.path().join("unborn");
    fs::create_dir_all(&unborn).unwrap();
    git(&unborn, &["init", "-q"]);
    assert_eq!(
        names(&claude(&unborn, Some(&config), later()).unwrap()),
        [("mine", "personal")]
    );
    assert_eq!(
        names(&claude(&root.path().join("missing"), None, later()).unwrap()),
        []
    );
}

#[test]
fn the_list_stops_at_its_bounds_and_says_so() {
    let root = tempfile::tempdir().unwrap();
    let config = root.path().join("config");
    for i in 0..LIMIT + 5 {
        write(
            &config.join(format!("skills/s{i:04}/SKILL.md")),
            "---\n---\n",
        );
    }
    let found = claude(&root.path().join("none"), Some(&config), later()).unwrap();
    assert_eq!(found.skills.len(), LIMIT);
    assert!(found.truncated);
    let late = claude(&root.path().join("none"), Some(&config), Instant::now()).unwrap();
    assert!(late.skills.is_empty() && late.truncated);
    let value = reply(found);
    assert!(serde_json::to_vec(&value).unwrap().len() <= REPLY_BYTES + 4096);
    assert_eq!(value["truncated"], true);
}

#[test]
fn a_fifo_among_the_users_skills_is_skipped_without_waiting() {
    let root = tempfile::tempdir().unwrap();
    let config = root.path().join("config");
    fs::create_dir_all(config.join("skills/stuck")).unwrap();
    fs::create_dir_all(config.join("commands")).unwrap();
    for fifo in [
        config.join("skills/stuck/SKILL.md"),
        config.join("commands/wait.md"),
    ] {
        assert!(Command::new("mkfifo")
            .arg(&fifo)
            .status()
            .unwrap()
            .success());
    }
    write(&config.join("skills/fine/SKILL.md"), "---\n---\n");
    let started = Instant::now();
    let found = claude(&root.path().join("none"), Some(&config), later()).unwrap();
    assert!(started.elapsed() < Duration::from_secs(1));
    assert_eq!(names(&found), [("fine", "personal")]);
}

#[test]
fn committed_skills_past_the_output_bound_keep_those_that_fit_and_say_so() {
    let root = tempfile::tempdir().unwrap();
    let repo = root.path().join("repo");
    fs::create_dir_all(&repo).unwrap();
    git(&repo, &["init", "-q", "-b", "main"]);
    let filler = "x".repeat(60 * 1024);
    for i in 0..20 {
        write(
            &repo.join(format!(".claude/skills/s{i:02}/SKILL.md")),
            &format!("---\ndescription: number {i}\n---\n{filler}\n"),
        );
    }
    // A skill and a command of one name: the skill is offered.
    write(
        &repo.join(".claude/skills/a-twin/SKILL.md"),
        "---\ndescription: The skill\n---\n",
    );
    write(&repo.join(".claude/commands/a-twin.md"), "The command\n");
    git(&repo, &["add", "."]);
    git(&repo, &["commit", "-qm", "skills"]);
    let found = claude(&repo, None, later()).unwrap();
    assert!(found.truncated);
    assert!(
        found.skills.len() >= 10 && found.skills.len() < 21,
        "{}",
        found.skills.len()
    );
    assert_eq!(found.skills[0].name, "a-twin");
    assert_eq!(found.skills[0].description, "The skill");
    assert_eq!(found.skills[1].name, "s00");
}

#[test]
fn an_unborn_head_or_a_plain_folder_isnt_a_cut_list_but_a_failed_read_is() {
    let root = tempfile::tempdir().unwrap();
    let unborn = root.path().join("unborn");
    fs::create_dir_all(&unborn).unwrap();
    git(&unborn, &["init", "-q"]);
    assert!(!claude(&unborn, None, later()).unwrap().truncated);
    let plain = root.path().join("plain");
    fs::create_dir_all(&plain).unwrap();
    assert!(!codex(&plain, None, None, later()).unwrap().truncated);
    assert!(
        !claude(&root.path().join("missing"), None, later())
            .unwrap()
            .truncated
    );
    // A `.git` Git can't read is no plain folder: its skills are unknown.
    let unreadable = root.path().join("unreadable");
    fs::create_dir_all(unreadable.join(".git")).unwrap();
    assert!(claude(&unreadable, None, later()).unwrap().truncated);
    // A repository Git can't read: a commit whose objects are gone.
    let broken = root.path().join("broken");
    fs::create_dir_all(&broken).unwrap();
    git(&broken, &["init", "-q", "-b", "main"]);
    write(&broken.join(".claude/skills/x/SKILL.md"), "---\n---\n");
    git(&broken, &["add", "."]);
    git(&broken, &["commit", "-qm", "x"]);
    fs::remove_dir_all(broken.join(".git/objects")).unwrap();
    fs::create_dir_all(broken.join(".git/objects")).unwrap();
    let found = claude(&broken, None, later()).unwrap();
    assert!(found.skills.is_empty() && found.truncated);
}

#[test]
fn a_failed_project_read_still_lists_the_plugins_after_it() {
    let root = tempfile::tempdir().unwrap();
    let (broken, config, plugin) = (
        root.path().join("broken"),
        root.path().join("config"),
        root.path().join("plugin"),
    );
    fs::create_dir_all(&broken).unwrap();
    git(&broken, &["init", "-q", "-b", "main"]);
    write(&broken.join("README"), "x\n");
    git(&broken, &["add", "."]);
    git(&broken, &["commit", "-qm", "x"]);
    fs::remove_dir_all(broken.join(".git/objects")).unwrap();
    fs::create_dir_all(broken.join(".git/objects")).unwrap();
    write(&plugin.join("skills/lint/SKILL.md"), "---\n---\n");
    write(
        &config.join("plugins/installed_plugins.json"),
        &json!({"plugins": {"tools@m": [{"scope": "user", "installPath": plugin}]}}).to_string(),
    );
    write(
        &config.join("settings.json"),
        r#"{"enabledPlugins": {"tools@m": true}}"#,
    );
    let found = claude(&broken, Some(&config), later()).unwrap();
    assert_eq!(names(&found), [("tools:lint", "plugin")]);
    assert!(found.truncated);
}
