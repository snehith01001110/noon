//! A process can keep using a task directory through a bound Unix socket even
//! if it has no open regular file there. Inspect the kernel list passively.
use anyhow::{ensure, Result};
use std::{
    fs,
    os::unix::{ffi::OsStrExt, fs::FileTypeExt},
    path::{Component, Path, PathBuf},
};

pub(super) fn refuse(folder: &Path, original: &Path, aliases: &[PathBuf]) -> Result<()> {
    let folder = folder.canonicalize()?;
    let sockets = addresses()?;
    ensure!(
        !sockets.iter().any(|socket| if socket.is_absolute() {
            socket.starts_with(&folder)
                || socket.starts_with(original)
                || aliases.iter().any(|root| socket.starts_with(root))
        } else {
            // The kernel can remember a relative bind even after the process
            // changes directory. Keep a matching socket node in that case.
            socket
                .components()
                .all(|part| matches!(part, Component::Normal(_) | Component::CurDir))
                && fs::symlink_metadata(folder.join(socket))
                    .is_ok_and(|metadata| metadata.file_type().is_socket())
        }),
        "A program is using this task's temporary files through a Unix socket"
    );
    Ok(())
}

fn paths(list: &[u8], columns: usize) -> Vec<PathBuf> {
    list.split(|byte| *byte == b'\n')
        .filter_map(|mut line| {
            for _ in 0..columns {
                line = line.trim_ascii_start();
                line = &line[line.iter().position(u8::is_ascii_whitespace)?..];
            }
            let name = line.trim_ascii_start();
            (!name.is_empty()).then(|| PathBuf::from(std::ffi::OsStr::from_bytes(name)))
        })
        .collect()
}

#[cfg(target_os = "linux")]
fn addresses() -> Result<Vec<PathBuf>> {
    Ok(paths(&fs::read("/proc/net/unix")?, 7))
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
    Ok(paths(&output.stdout, 8))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::{BufRead, BufReader},
        process::{Command, Stdio},
    };

    #[test]
    fn recognizes_relative_sockets_after_the_owner_changes_directory() -> Result<()> {
        let folder = tempfile::tempdir()?;
        let mut holder = Command::new("python3")
            .args([
                "-c",
                concat!(
                    "import os, socket, sys\n",
                    "s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)\n",
                    "s.bind('fixture-relative.sock')\n",
                    "os.chdir('/')\n",
                    "print('ready', flush=True)\n",
                    "sys.stdin.read()\n",
                ),
            ])
            .current_dir(folder.path())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;
        let mut ready = String::new();
        BufReader::new(holder.stdout.take().unwrap()).read_line(&mut ready)?;
        let refused = refuse(folder.path(), folder.path(), &[]);
        drop(holder.stdin.take());
        let status = holder.wait()?;
        assert_eq!(ready.trim(), "ready");
        assert!(status.success());
        assert!(refused.is_err());
        refuse(folder.path(), folder.path(), &[])
    }
}
