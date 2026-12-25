//! A process can keep using a task directory through a bound Unix socket even
//! if it has no open regular file there. Inspect the kernel list passively.
use anyhow::{ensure, Result};
use std::path::{Path, PathBuf};

pub(super) fn refuse(folder: &Path, original: &Path, aliases: &[PathBuf]) -> Result<()> {
    let folder = folder.canonicalize()?;
    let sockets = addresses()?;
    ensure!(
        !sockets.iter().any(|socket| socket.starts_with(&folder)
            || socket.starts_with(original)
            || aliases.iter().any(|root| socket.starts_with(root))),
        "A program is using this task's temporary files through a Unix socket"
    );
    Ok(())
}

fn paths(list: &str, columns: usize) -> Vec<PathBuf> {
    list.lines()
        .filter_map(|mut line| {
            for _ in 0..columns {
                line = line.trim_start();
                line = &line[line.find(char::is_whitespace)?..];
            }
            let path = Path::new(line.trim_start());
            path.is_absolute().then(|| path.to_owned())
        })
        .collect()
}

#[cfg(target_os = "linux")]
fn addresses() -> Result<Vec<PathBuf>> {
    Ok(paths(&std::fs::read_to_string("/proc/net/unix")?, 7))
}

#[cfg(target_os = "macos")]
fn addresses() -> Result<Vec<PathBuf>> {
    let output = std::process::Command::new("/usr/sbin/netstat")
        .args(["-an", "-f", "unix"])
        .output()?;
    ensure!(
        output.status.success(),
        "The list of live Unix sockets couldn't be read"
    );
    Ok(paths(&String::from_utf8_lossy(&output.stdout), 8))
}
