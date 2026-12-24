//! Bounded subprocess probes for the installed CLI and its offline model catalog.
use serde::Deserialize;
use std::{
    collections::BTreeSet,
    io::Read,
    os::unix::process::CommandExt,
    path::Path,
    process::{Command, Stdio},
    time::{Duration, Instant},
};

/// Read the picker entries from the installed binary without refreshing the
/// catalog or loading the user's account or model-provider configuration.
pub(crate) fn bundled_models(program: &Path) -> Vec<String> {
    let output = probe(
        program,
        &["debug", "models", "--bundled"],
        Instant::now() + Duration::from_secs(2),
    );
    output
        .as_deref()
        .map(parse_bundled_models)
        .unwrap_or_default()
}

fn parse_bundled_models(output: &str) -> Vec<String> {
    #[derive(Deserialize)]
    struct Catalog {
        models: Vec<serde_json::Value>,
    }
    #[derive(Deserialize)]
    struct Model {
        slug: String,
        visibility: String,
        priority: u32,
    }
    let Ok(catalog) = serde_json::from_str::<Catalog>(output) else {
        return Vec::new();
    };
    let mut models: Vec<Model> = catalog
        .models
        .into_iter()
        .filter_map(|entry| serde_json::from_value::<Model>(entry).ok())
        .filter(|model| {
            model.visibility == "list"
                && model.slug.len() <= 128
                && model.slug.starts_with(|c: char| c.is_ascii_alphanumeric())
                && model
                    .slug
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-._:/".contains(&b))
        })
        .collect();
    models.sort_by_key(|model| model.priority);
    let mut seen = BTreeSet::new();
    models
        .into_iter()
        .map(|model| model.slug)
        .filter(|slug| seen.insert(slug.clone()))
        .take(64)
        .collect()
}

pub(crate) fn probe(program: &Path, args: &[&str], deadline: Instant) -> Option<String> {
    use std::os::fd::AsRawFd;
    if Instant::now() >= deadline {
        return None;
    }
    let mut command = Command::new(program);
    // RG1: as the agent will run, for example finding `node` on the user's PATH.
    crate::login_env::apply(&mut command);
    let mut child = command
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn()
        .ok()?;
    let Some(mut stdout) = child.stdout.take() else {
        stop_probe(&mut child);
        return None;
    };
    let fd = stdout.as_raw_fd();
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
        stop_probe(&mut child);
        return None;
    }
    let output_limit = match args {
        // Codex 0.180.0 includes about 1 MiB of model metadata and prompt templates.
        ["debug", "models", "--bundled"] => 4 * 1024 * 1024,
        ["features", "list"] => 32 * 1024,
        _ => 16 * 1024,
    };
    let mut bytes = Vec::new();
    loop {
        let mut buf = [0; 4096];
        let read = match stdout.read(&mut buf) {
            Ok(n) => n,
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => 0,
            Err(_) => {
                stop_probe(&mut child);
                return None;
            }
        };
        bytes.extend_from_slice(&buf[..read]);
        if bytes.len() > output_limit || Instant::now() >= deadline {
            // Still an owned, unreaped process: also clean up probe descendants.
            stop_probe(&mut child);
            return None;
        }
        // Observe exit without reaping: the leader PID/process-group ID must
        // remain ours until any inherited descendants have been terminated.
        let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
        let result = unsafe {
            libc::waitid(
                libc::P_PID,
                child.id(),
                &mut info,
                libc::WEXITED | libc::WNOHANG | libc::WNOWAIT,
            )
        };
        if result != 0 {
            stop_probe(&mut child);
            return None;
        }
        if unsafe { info.si_pid() } != 0 {
            unsafe {
                libc::kill(-(child.id() as i32), libc::SIGKILL);
            }
            let status = child.wait().ok()?;
            // Drain buffered output after exit without waiting on inherited pipes.
            loop {
                match stdout.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        bytes.extend_from_slice(&buf[..n]);
                        if bytes.len() > output_limit {
                            return None;
                        }
                    }
                }
            }
            return status
                .success()
                .then(|| String::from_utf8(bytes).ok())
                .flatten();
        }
        if read == 0 {
            std::thread::sleep(Duration::from_millis(2));
        }
    }
}

fn stop_probe(child: &mut std::process::Child) {
    // Only used while the child has not been reaped, so its process group is owned.
    unsafe {
        libc::kill(-(child.id() as i32), libc::SIGKILL);
    }
    let _ = child.wait();
}
