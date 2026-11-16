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
    // Filters (Git LFS) still run: the checkout needs their content.
    command
        .env("GIT_CONFIG_COUNT", "2")
        .env("GIT_CONFIG_KEY_0", "core.hooksPath")
        .env("GIT_CONFIG_VALUE_0", "/dev/null")
        .env("GIT_CONFIG_KEY_1", "core.fsmonitor")
        .env("GIT_CONFIG_VALUE_1", "false");
}
pub fn git(path: &Path, args: &[&str]) -> Result<String> {
    let mut command = Command::new(crate::platform::git());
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
    if !status.success() {
        bail!(
            "Git: {}",
            String::from_utf8_lossy(&err.join().unwrap_or_default())
        );
    }
    Ok(String::from_utf8(out.join().unwrap_or_default())?
        .trim_end()
        .to_string())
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
    // PL2: the repository is checked when the lock is taken (`locked_within`
    // checks it first, before anything is written) and again under it.
    if Path::new(repo) != identity.root() {
        bail!("Workspace request contradicts repository identity");
    }
    // SK2b: at once if it is free; otherwise the runtime is told this task
    // waits its turn (other work holds it), then waits.
    let mut out = std::io::stdout();
    let immediate = identity.locked_within(Duration::from_millis(1));
    let lock = match immediate {
        Ok(lock) => Ok(lock),
        Err(error)
            if matches!(
                error.downcast_ref::<iso_code::WorktreeError>(),
                Some(iso_code::WorktreeError::StateLockContention { .. })
            ) =>
        {
            out.write_all(crate::server::WORKSPACE_WAITING.as_bytes())?;
            out.flush()?;
            identity.locked_within(crate::repository_identity::PREPARATION_LOCK_WAIT)
        }
        Err(error) => Err(error),
    };
    let _lock = lock.map_err(
        |error| match error.downcast_ref::<iso_code::WorktreeError>() {
            Some(iso_code::WorktreeError::StateLockContention { .. }) => anyhow::anyhow!(
                "{}. Nothing was checked out.",
                crate::repository_identity::WAITED_TOO_LONG
            ),
            _ => error,
        },
    )?;
    // The runtime's 45 s preparation deadline restarts here, for the checkout.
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
        // The same directories (RID1: a device number can change after a restart).
        || !identity.agrees(&owner.root, &owner.common)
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
