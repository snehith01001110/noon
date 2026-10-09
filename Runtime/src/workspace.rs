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
}
pub fn git(path: &Path, args: &[&str]) -> Result<String> {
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
    let _lock = identity.locked()?;
    let root = identity.root();
    let common = identity.common();
    let mut config = iso_code::Config::default();
    config.home_override = Some(common.join("atlas-iso"));
    config.creator_name = "Atlas".into();
    config.offline = true;
    config.lock_timeout_ms = 5000;
    // Fail closed before Manager's legacy startup reconciliation can run.
    iso_code::state::read_state(root, config.home_override.as_deref())?;
    let manager = iso_code::Manager::new(root, config)?;
    let mut options = iso_code::CreateOptions::default();
    options.lock = true;
    options.lock_reason = Some("Atlas workspace: retain until explicitly reviewed".into());
    identity.validate()?;
    let (handle, _) = manager.create(branch, &target, options)?;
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
