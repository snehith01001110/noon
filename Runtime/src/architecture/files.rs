//! Publication files: `<generation>.<tier>.json` holding a 64-hex SHA-256 of the
//! body, a newline, then the canonical bytes. Written temp + fsync + rename +
//! directory fsync relative to a directory descriptor.
//!
//! The worker writes only per-run staging names, `.<generation>.<run_id>.pending`
//! and, for the full tier, `.<generation>.<run_id>.full.pending`.
//! The runtime renames a staged file to its final name after verifying it, and
//! only for the run it currently owns. An orphaned or killed worker can therefore
//! never produce or replace a final publication; leftovers are swept.

use super::model::{Publication, Tier, MAX_BYTES};
use anyhow::{bail, Context, Result};
use sha2::{Digest, Sha256};
use std::ffi::{CStr, CString};
use std::fs::File;
use std::io::{Read, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::io::{AsRawFd, FromRawFd};
use std::path::Path;

/// Opens (creating with mode 0700) a private directory without following a link.
pub fn private_directory(path: &Path) -> Result<File> {
    match std::fs::DirBuilder::new()
        .mode(0o700)
        .recursive(true)
        .create(path)
    {
        Ok(()) => {}
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(error) => return Err(error.into()),
    }
    let dir = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(path)
        .with_context(|| format!("architecture directory {} is unavailable", path.display()))?;
    dir.set_permissions(std::fs::Permissions::from_mode(0o700))?;
    Ok(dir)
}

/// Opens an existing private directory without following a link or creating
/// it (CL4: cleanup and restore must not recreate a forgotten project's folder).
pub fn existing_directory(path: &Path) -> Result<File> {
    std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(path)
        .with_context(|| format!("architecture directory {} is unavailable", path.display()))
}

pub fn file_name(generation: u64, tier: Tier) -> String {
    format!("{generation}.{}.json", tier.as_str())
}

/// Parses `<generation>.<tier>.json`.
pub fn parse_name(name: &str) -> Option<(u64, Tier)> {
    let stem = name.strip_suffix(".json")?;
    let (generation, tier) = stem.split_once('.')?;
    if generation.is_empty()
        || (generation.len() > 1 && generation.starts_with('0'))
        || !generation.bytes().all(|b| b.is_ascii_digit())
    {
        return None;
    }
    Some((generation.parse().ok()?, Tier::parse(tier)?))
}

pub(crate) fn entries(dir: &File) -> Result<Vec<String>> {
    // Read the listing through a duplicate so the caller's descriptor stays usable.
    let fd = unsafe { libc::dup(dir.as_raw_fd()) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    let stream = unsafe { libc::fdopendir(fd) };
    if stream.is_null() {
        unsafe { libc::close(fd) };
        return Err(std::io::Error::last_os_error().into());
    }
    unsafe { libc::rewinddir(stream) };
    let mut names = Vec::new();
    loop {
        let entry = unsafe { libc::readdir(stream) };
        if entry.is_null() {
            break;
        }
        let name = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) };
        if let Ok(name) = name.to_str() {
            if name != "." && name != ".." {
                names.push(name.to_owned());
            }
        }
    }
    unsafe { libc::closedir(stream) };
    names.sort();
    Ok(names)
}

fn unlink(dir: &File, name: &str) -> Result<()> {
    let name = CString::new(name)?;
    if unsafe { libc::unlinkat(dir.as_raw_fd(), name.as_ptr(), 0) } != 0 {
        let error = std::io::Error::last_os_error();
        if error.kind() != std::io::ErrorKind::NotFound {
            return Err(error.into());
        }
    }
    Ok(())
}

pub fn pending_name(generation: u64, run_id: &str) -> String {
    format!(".{generation}.{run_id}.pending")
}

/// The staging name of one tier: the structure tier keeps [`pending_name`], the
/// full tier is `.<generation>.<run_id>.full.pending`.
pub fn pending_tier_name(generation: u64, run_id: &str, tier: Tier) -> String {
    match tier {
        Tier::Structure => pending_name(generation, run_id),
        Tier::Full => format!(".{generation}.{run_id}.full.pending"),
    }
}

/// The generation of a staging name.
fn pending_generation(name: &str) -> Option<u64> {
    let stem = name.strip_prefix('.')?.strip_suffix(".pending")?;
    let (generation, _) = stem.split_once('.')?;
    generation.parse().ok()
}

/// Renames a verified staging file to its final name, durably.
pub fn promote(dir: &File, pending: &str, name: &str) -> Result<()> {
    let (from, to) = (CString::new(pending)?, CString::new(name)?);
    if unsafe { libc::renameat(dir.as_raw_fd(), from.as_ptr(), dir.as_raw_fd(), to.as_ptr()) } != 0
    {
        return Err(std::io::Error::last_os_error().into());
    }
    dir.sync_all()?;
    Ok(())
}

/// Removes every staging file. Call only when no run of this directory is current.
pub fn sweep_pending(dir: &File) -> Result<usize> {
    let mut removed = 0;
    for name in entries(dir)? {
        if pending_generation(&name).is_some() || (name.starts_with('.') && name.ends_with(".tmp"))
        {
            unlink(dir, &name)?;
            removed += 1;
        }
    }
    Ok(removed)
}

/// Removes temporary files left by a killed writer.
pub fn sweep_temporaries(dir: &File) -> Result<usize> {
    let mut removed = 0;
    for name in entries(dir)? {
        if name.starts_with('.') && name.ends_with(".tmp") {
            unlink(dir, &name)?;
            removed += 1;
        }
    }
    Ok(removed)
}

/// Removes every publication and staging file of `generation`, for a failed or
/// discarded run.
pub fn remove_generation(dir: &File, generation: u64) -> Result<()> {
    for name in entries(dir)? {
        if parse_name(&name).is_some_and(|(g, _)| g == generation)
            || pending_generation(&name) == Some(generation)
        {
            unlink(dir, &name)?;
        }
    }
    Ok(())
}

/// Removes the staging files of `generation` and nothing else: a tier the run
/// already published stays (SF1: the structure tier is promoted before the run
/// ends, so a run that fails or times out afterwards keeps it).
pub fn remove_pending_generation(dir: &File, generation: u64) -> Result<()> {
    for name in entries(dir)? {
        if pending_generation(&name) == Some(generation) {
            unlink(dir, &name)?;
        }
    }
    Ok(())
}

/// Keeps the `keep` newest generations of publication files, and the newest
/// generation that has a full tier, and removes the rest. Runs that stop after
/// the structure tier (SF1) would otherwise push the last full map out.
pub fn prune(dir: &File, keep: usize) -> Result<()> {
    let names = entries(dir)?;
    let generations: std::collections::BTreeSet<u64> = names
        .iter()
        .filter_map(|n| parse_name(n))
        .map(|(g, _)| g)
        .collect();
    let newest_full = names
        .iter()
        .filter_map(|n| parse_name(n))
        .filter(|(_, tier)| *tier == Tier::Full)
        .map(|(g, _)| g)
        .max();
    for old in generations.iter().rev().skip(keep) {
        if Some(*old) != newest_full {
            remove_generation(dir, *old)?;
        }
    }
    Ok(())
}

/// Final publication files of `tier`, as `(generation, name)` in generation order.
pub fn finals(dir: &File, tier: Tier) -> Result<Vec<(u64, String)>> {
    let mut found: Vec<(u64, String)> = entries(dir)?
        .into_iter()
        .filter_map(|name| {
            parse_name(&name)
                .filter(|(_, t)| *t == tier)
                .map(|(g, _)| (g, name))
        })
        .collect();
    found.sort();
    Ok(found)
}

/// The newest generation present, if any.
pub fn latest_generation(dir: &File) -> Result<Option<u64>> {
    Ok(entries(dir)?
        .iter()
        .filter_map(|n| parse_name(n))
        .map(|(g, _)| g)
        .max())
}

/// Writes `body` as `name` atomically and durably; returns the body's SHA-256 (hex).
pub fn write(dir: &File, name: &str, body: &[u8]) -> Result<String> {
    if body.len() > MAX_BYTES {
        bail!("publication is larger than 64 MiB");
    }
    let checksum = format!("{:x}", Sha256::digest(body));
    let temporary = CString::new(format!(".{}.tmp", crate::ids::Uuid::new_v4()))?;
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            temporary.as_ptr(),
            libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            0o600,
        )
    };
    if fd < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    let mut file = unsafe { File::from_raw_fd(fd) };
    let result = (|| -> Result<()> {
        file.write_all(checksum.as_bytes())?;
        file.write_all(b"\n")?;
        file.write_all(body)?;
        file.sync_all()?;
        let target = CString::new(name)?;
        if unsafe {
            libc::renameat(
                dir.as_raw_fd(),
                temporary.as_ptr(),
                dir.as_raw_fd(),
                target.as_ptr(),
            )
        } != 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
        dir.sync_all()?;
        Ok(())
    })();
    if result.is_err() {
        let _ = unlink(dir, temporary.to_str().unwrap_or_default());
    }
    result.map(|()| checksum)
}

/// Writes a small plain file (a project's settings or last run, SM27) the same
/// way: temp, fsync, rename, directory fsync, relative to `dir`.
pub fn write_plain(dir: &File, name: &str, body: &[u8]) -> Result<()> {
    let temporary = CString::new(format!(".{}.tmp", crate::ids::Uuid::new_v4()))?;
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            temporary.as_ptr(),
            libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            0o600,
        )
    };
    if fd < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    let mut file = unsafe { File::from_raw_fd(fd) };
    let result = (|| -> Result<()> {
        file.write_all(body)?;
        file.sync_all()?;
        let target = CString::new(name)?;
        if unsafe {
            libc::renameat(
                dir.as_raw_fd(),
                temporary.as_ptr(),
                dir.as_raw_fd(),
                target.as_ptr(),
            )
        } != 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
        dir.sync_all()?;
        Ok(())
    })();
    if result.is_err() {
        let _ = unlink(dir, temporary.to_str().unwrap_or_default());
    }
    result
}

/// Reads a small plain file relative to `dir`, without following a link or
/// blocking on a FIFO; None when it is missing, not a regular file, or over
/// `limit` bytes.
pub fn read_plain(dir: &File, name: &str, limit: usize) -> Option<Vec<u8>> {
    let target = CString::new(name).ok()?;
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            target.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        return None;
    }
    let file = unsafe { File::from_raw_fd(fd) };
    if !file.metadata().ok()?.is_file() {
        return None;
    }
    let mut bytes = Vec::new();
    file.take(limit as u64 + 1).read_to_end(&mut bytes).ok()?;
    (bytes.len() <= limit).then_some(bytes)
}

/// Reads `name`, checks its checksum line and fully validates the publication.
pub fn read(dir: &File, name: &str) -> Result<(Publication, String)> {
    let c_name = CString::new(name)?;
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            c_name.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        return Err(std::io::Error::last_os_error())
            .with_context(|| format!("publication {name} is unavailable"));
    }
    let file = unsafe { File::from_raw_fd(fd) };
    if !file.metadata()?.is_file() {
        bail!("publication {name} is not a regular file");
    }
    let mut bytes = Vec::new();
    file.take((MAX_BYTES + 66) as u64).read_to_end(&mut bytes)?;
    if bytes.len() < 66 || bytes.len() > MAX_BYTES + 65 || bytes[64] != b'\n' {
        bail!("publication {name} has an invalid size or header");
    }
    let (header, body) = (&bytes[..64], &bytes[65..]);
    let checksum = format!("{:x}", Sha256::digest(body));
    if header != checksum.as_bytes() {
        bail!("publication {name} fails its checksum");
    }
    let publication = super::validate::decode_publication(body)
        .map_err(|error| anyhow::anyhow!("publication {name} is invalid: {error}"))?;
    Ok((publication, checksum))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn folder() -> (tempfile::TempDir, File) {
        let temp = tempfile::tempdir().unwrap();
        let dir = private_directory(&temp.path().join("publications")).unwrap();
        (temp, dir)
    }

    fn touch(dir: &File, names: &[&str]) {
        for name in names {
            write_plain(dir, name, b"x").unwrap();
        }
    }

    #[test]
    fn a_failed_run_loses_only_its_staging_files() {
        let (_temp, dir) = folder();
        // SF1: generation 3 published its structure tier, then its run failed
        // with the full tier still staged.
        let run = "11111111-2222-4333-8444-555555555555";
        touch(
            &dir,
            &[
                "2.full.json",
                "3.structure.json",
                &pending_tier_name(3, run, Tier::Full),
                &pending_name(4, run),
            ],
        );
        remove_pending_generation(&dir, 3).unwrap();
        assert_eq!(
            entries(&dir).unwrap(),
            vec![
                pending_name(4, run),
                "2.full.json".to_string(),
                "3.structure.json".to_string()
            ]
        );
    }

    #[test]
    fn pruning_keeps_the_newest_full_tier() {
        let (_temp, dir) = folder();
        // Runs 3 to 5 stopped after their structure tier; run 2 has the last full map.
        touch(
            &dir,
            &[
                "1.full.json",
                "1.structure.json",
                "2.full.json",
                "2.structure.json",
                "3.structure.json",
                "4.structure.json",
                "5.structure.json",
            ],
        );
        prune(&dir, 2).unwrap();
        assert_eq!(
            entries(&dir).unwrap(),
            vec![
                "2.full.json",
                "2.structure.json",
                "4.structure.json",
                "5.structure.json"
            ]
        );
        // Once a newer full tier exists, the older one goes.
        touch(&dir, &["6.full.json", "6.structure.json"]);
        prune(&dir, 2).unwrap();
        assert_eq!(
            entries(&dir).unwrap(),
            vec!["5.structure.json", "6.full.json", "6.structure.json"]
        );
    }
}
