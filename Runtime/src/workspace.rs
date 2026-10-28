use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::os::unix::process::CommandExt;
use std::{
    io::{BufReader, Read, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::{Duration, Instant},
};

pub fn clean_git(command: &mut Command) {
    configure_git(command, &[]);
}

fn configure_git(command: &mut Command, extra: &[(String, String)]) {
    for name in [
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_INDEX_FILE",
        "GIT_COMMON_DIR",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    ] {
        command.env_remove(name);
    }
    command.env("GIT_TERMINAL_PROMPT", "0");
    // No repository-configured program runs on Atlas's own account: a
    // checkout hook (`post-checkout`, `core.hooksPath`) or fsmonitor command
    // an agent left in the shared `.git` would otherwise run at every later
    // task start. Only the user's Merge runs their hooks (`merge.rs`).
    // Workspace creation also resets the programs the repository's own
    // configuration names (`creation_overrides`).
    let overrides = [("core.hooksPath", "/dev/null"), ("core.fsmonitor", "false")]
        .into_iter()
        .chain(extra.iter().map(|(k, v)| (k.as_str(), v.as_str())));
    let mut count = 0;
    for (index, (key, value)) in overrides.enumerate() {
        command
            .env(format!("GIT_CONFIG_KEY_{index}"), key)
            .env(format!("GIT_CONFIG_VALUE_{index}"), value);
        count = index + 1;
    }
    command.env("GIT_CONFIG_COUNT", count.to_string());
}

/// Configuration naming a program that Git or Git LFS can run while a workspace is
/// checked out: filter drivers (with `core.attributesFile`, an agent needs no commit to
/// apply one), Git LFS transfer agents and extensions, and credential prompts (Git LFS
/// downloads missing objects).
const PROGRAM_KEYS: &str = r"^(filter\..+\.(clean|smudge|process)|lfs\.customtransfer\..+\.path|lfs\.standalonetransferagent|lfs\.extension\..+\.(clean|smudge)|credential\.helper|credential\..+\.helper|core\.askpass|core\.sshcommand)$";

/// Commands `git lfs install` writes, which a repository's own configuration may keep.
const LFS_COMMANDS: [(&str, &str); 5] = [
    ("filter.lfs.clean", "git-lfs clean -- %f"),
    ("filter.lfs.smudge", "git-lfs smudge -- %f"),
    ("filter.lfs.smudge", "git-lfs smudge --skip -- %f"),
    ("filter.lfs.process", "git-lfs filter-process"),
    ("filter.lfs.process", "git-lfs filter-process --skip"),
];

/// Workspace creation with the user's own programs only. Agents share the repository's
/// `.git`, so its local (and worktree) configuration can name a program that would run
/// at every later task start; such a key is reset and the values from the user's
/// system and global configuration are set again, in order. Git LFS's standard commands
/// stay. A filter left without a program checks files out as stored.
pub fn clean_git_for_creation(command: &mut Command, repository: &Path) -> Result<()> {
    let (_, listing) = git_status(
        repository,
        &[
            "config",
            "--show-scope",
            "--null",
            "--get-regexp",
            PROGRAM_KEYS,
        ],
        true,
    )
    .context("Couldn't read the repository's Git configuration")?;
    if listing.len() >= 65536 {
        bail!("The repository's Git configuration names too many programs to check");
    }
    configure_git(command, &creation_overrides(&listing)?);
    Ok(())
}

/// `config --show-scope --null` records: `scope NUL key LF value NUL`.
fn creation_overrides(listing: &[u8]) -> Result<Vec<(String, String)>> {
    let mut entries: Vec<(bool, String, String)> = vec![];
    let mut fields = listing.split(|b| *b == 0);
    while let Some(scope) = fields.next().filter(|s| !s.is_empty()) {
        let record = fields
            .next()
            .filter(|record| !record.is_empty())
            .context("Malformed Git configuration listing")?;
        let record = std::str::from_utf8(record).context("Git configuration isn't UTF-8")?;
        let (key, value) = record.split_once('\n').unwrap_or((record, ""));
        let repository = matches!(scope, b"local" | b"worktree");
        entries.push((repository, key.to_owned(), value.to_owned()));
    }
    let mut overrides = vec![];
    let mut reset: Vec<&str> = vec![];
    for (repository, key, value) in &entries {
        let standard = LFS_COMMANDS.contains(&(key.as_str(), value.as_str()));
        if !*repository || standard || reset.contains(&key.as_str()) {
            continue;
        }
        reset.push(key);
        overrides.push((key.clone(), String::new()));
        overrides.extend(
            entries
                .iter()
                .filter(|(repository, other, _)| !repository && other == key)
                .map(|(_, key, value)| (key.clone(), value.clone())),
        );
        if let Some(driver) = key
            .strip_prefix("filter.")
            .and_then(|rest| rest.rsplit_once('.'))
            .map(|(driver, _)| driver)
        {
            let required = format!("filter.{driver}.required");
            if !overrides.iter().any(|(k, _)| *k == required) {
                overrides.push((required, "false".into()));
            }
        }
    }
    // `required` must follow every reset of its driver's commands.
    overrides.sort_by_key(|(key, _)| key.ends_with(".required"));
    Ok(overrides)
}

pub fn git(path: &Path, args: &[&str]) -> Result<String> {
    let (_, out) = git_status(path, args, false)?;
    Ok(String::from_utf8(out)?.trim_end().to_string())
}

/// `git()` with its 5 s deadline and 64 KiB bound, returning raw output; with
/// `none_found`, exit status 1 (nothing matched) is an empty answer, not an error.
fn git_status(path: &Path, args: &[&str], none_found: bool) -> Result<(bool, Vec<u8>)> {
    let mut command = Command::new("/usr/bin/git");
    command
        .arg("-C")
        .arg(path)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .process_group(0);
    clean_git(&mut command);
    let mut child = command.spawn()?;
    let stdout = child.stdout.take().unwrap();
    let stderr = child.stderr.take().unwrap();
    let read = |mut pipe: Box<dyn Read + Send>| -> Vec<u8> {
        let mut data = Vec::new();
        let _ = pipe.by_ref().take(65536).read_to_end(&mut data);
        data
    };
    let out = std::thread::spawn(move || read(Box::new(stdout)));
    let err = std::thread::spawn(move || read(Box::new(stderr)));
    let start = Instant::now();
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        if start.elapsed() > Duration::from_secs(5) {
            unsafe {
                libc::kill(-(child.id() as i32), libc::SIGKILL);
            }
            let _ = child.wait();
            bail!("Git validation timed out");
        }
        std::thread::sleep(Duration::from_millis(10));
    };
    if none_found && status.code() == Some(1) {
        return Ok((false, vec![]));
    }
    if !status.success() {
        bail!(
            "Git: {}",
            String::from_utf8_lossy(&err.join().unwrap_or_default())
        );
    }
    Ok((true, out.join().unwrap_or_default()))
}
pub fn identify(path: &str) -> Result<(PathBuf, PathBuf)> {
    if path.contains(['\n', '\r', '\0']) {
        bail!("repository path contains unsupported control characters");
    }
    let path = Path::new(path)
        .canonicalize()
        .context("project folder does not exist")?;
    let root = PathBuf::from(git(&path, &["rev-parse", "--show-toplevel"])?).canonicalize()?;
    let common = PathBuf::from(git(
        &root,
        &["rev-parse", "--path-format=absolute", "--git-common-dir"],
    )?)
    .canonicalize()?;
    git(&root, &["rev-parse", "--verify", "HEAD^{commit}"])
        .context("project needs an initial Git commit")?;
    Ok((root, common))
}
/// Starts the message for a project at iso-code's worktree limit (see `create`).
pub const WORKSPACE_LIMIT: &str = "Too many task workspaces.";

// Runs in a separate, timed process. Killing this worker never removes a checkout.
pub fn create() -> Result<()> {
    let frame = crate::protocol::read_frame(&mut BufReader::new(std::io::stdin()))?
        .context("missing workspace request")?;
    let request: Value = serde_json::from_slice(&frame)?;
    let repo = request["repo"].as_str().context("missing repository")?;
    let target = PathBuf::from(request["workspace"].as_str().context("missing workspace")?);
    let branch = request["branch"].as_str().context("missing branch")?;
    let identity: crate::repository_identity::Repository =
        serde_json::from_value(request["repository_identity"].clone())?;
    identity.validate()?;
    if Path::new(repo) != identity.root() {
        bail!("Workspace request contradicts repository identity");
    }
    let _lock = identity.locked_within(crate::repository_identity::PREPARATION_LOCK_WAIT)?;
    // The runtime's 45 s preparation deadline restarts here, for the checkout.
    let mut out = std::io::stdout();
    out.write_all(crate::server::WORKSPACE_LOCKED.as_bytes())?;
    out.flush()?;
    let root = identity.root();
    let common = identity.common();
    let owner: iso_code::restricted::OwnerIntent =
        serde_json::from_value(request["atlas_owner_intent"].clone())?;
    if owner.root.path != root
        || owner.common.path != common
        || owner.path != target
        || owner.branch != branch
        || serde_json::to_value(&owner.root)? != request["repository_identity"]["root"]
        || serde_json::to_value(&owner.common)? != request["repository_identity"]["common"]
    {
        bail!("Noon owner intent contradicts frozen repository/session identity");
    }
    identity.validate()?;
    let (handle, _) = iso_code::Manager::create_owned(owner).map_err(|error| match error {
        // The app recognizes this wording and offers Workspace Cleanup.
        iso_code::WorktreeError::RateLimitExceeded { current, max } => anyhow::anyhow!(
            "{WORKSPACE_LIMIT} This project already has {current} worktrees, and a project can have at most {max}. Free finished task workspaces in Workspace Cleanup, or remove other Git worktrees of this project, then start the task again."
        ),
        other => other.into(),
    })?;
    identity.validate()?;
    let worktree = crate::repository_identity::Worktree::capture(
        &identity,
        &handle.path,
        &format!("refs/heads/{}", handle.branch),
    )?;
    let value = json!({"worktree_identity":worktree});
    writeln!(std::io::stdout(), "{value}")?;
    Ok(())
}

#[cfg(test)]
mod creation_tests {
    use super::creation_overrides;

    fn listing(entries: &[(&str, &str, &str)]) -> Vec<u8> {
        entries
            .iter()
            .flat_map(|(scope, key, value)| format!("{scope}\0{key}\n{value}\0").into_bytes())
            .collect()
    }

    fn owned(items: &[(&str, &str)]) -> Vec<(String, String)> {
        items
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect()
    }

    #[test]
    fn repository_programs_are_reset_and_the_users_are_kept() {
        let raw = listing(&[
            ("unknown", "credential.helper", "osxkeychain"),
            ("global", "filter.lfs.smudge", "git-lfs smudge -- %f"),
            ("global", "filter.crypt.smudge", "crypt smudge"),
            ("local", "filter.evil.smudge", "touch /tmp/x; cat"),
            ("local", "filter.crypt.smudge", "planted"),
            ("local", "filter.lfs.process", "git-lfs filter-process"),
            ("local", "filter.lfs.smudge", "sh -c planted"),
            ("local", "credential.helper", "!planted"),
            ("worktree", "lfs.customtransfer.x.path", "/tmp/agent"),
        ]);
        assert_eq!(
            creation_overrides(&raw).unwrap(),
            owned(&[
                ("filter.evil.smudge", ""),
                ("filter.crypt.smudge", ""),
                ("filter.crypt.smudge", "crypt smudge"),
                ("filter.lfs.smudge", ""),
                ("filter.lfs.smudge", "git-lfs smudge -- %f"),
                ("credential.helper", ""),
                ("credential.helper", "osxkeychain"),
                ("lfs.customtransfer.x.path", ""),
                ("filter.evil.required", "false"),
                ("filter.crypt.required", "false"),
                ("filter.lfs.required", "false"),
            ])
        );
    }

    #[test]
    fn standard_lfs_and_user_configuration_need_no_override() {
        let raw = listing(&[
            ("local", "filter.lfs.clean", "git-lfs clean -- %f"),
            ("local", "filter.lfs.smudge", "git-lfs smudge -- %f"),
            ("local", "filter.lfs.process", "git-lfs filter-process"),
            ("global", "core.sshcommand", "ssh -i key"),
            ("system", "filter.x.process", "x"),
        ]);
        assert!(creation_overrides(&raw).unwrap().is_empty());
        assert!(creation_overrides(b"").unwrap().is_empty());
        assert!(creation_overrides(b"local\0").is_err());
    }
}
