//! Per-project extraction cache (SM05) for adapter outputs (SM06+). A key binds
//! the file's content digest, its path, the adapter and its version, and the
//! profile, so a hit can only return what the same adapter computed from the same
//! bytes. Entries carry a checksum; a damaged entry is removed and treated as a
//! miss, never trusted. Its contents never reach a publication unvalidated, since
//! the worker validates every publication before writing it.
//!
//! The cache is per project (`architecture-v1/<project>/cache`), so one
//! repository's entries cannot be served to another.

use super::files;
use super::model::Versioned;
use anyhow::{bail, Result};
use sha2::{Digest, Sha256};
use std::ffi::CString;
use std::fs::File;
use std::io::Read;
use std::os::unix::io::{AsRawFd, FromRawFd};
use std::path::Path;

pub const DEFAULT_BUDGET: u64 = 64 * 1024 * 1024;
const MAX_ENTRY: usize = 8 * 1024 * 1024;

pub struct Cache {
    dir: File,
    budget: u64,
}

/// A cache key: SHA-256 (hex) over framed fields.
pub fn key(digest: &[u8; 32], path: &[u8], adapter: &Versioned, profile: &Versioned) -> String {
    let mut hasher = Sha256::new();
    for field in [
        &b"atlas.architecture.cache.v1"[..],
        digest,
        path,
        adapter.id.as_bytes(),
        adapter.version.to_string().as_bytes(),
        profile.id.as_bytes(),
        profile.version.to_string().as_bytes(),
    ] {
        hasher.update((field.len() as u64).to_be_bytes());
        hasher.update(field);
    }
    format!("{:x}", hasher.finalize())
}

impl Cache {
    pub fn open(path: &Path, budget: u64) -> Result<Self> {
        let dir = files::private_directory(path)?;
        files::sweep_temporaries(&dir)?;
        Ok(Self { dir, budget })
    }

    fn name(key: &str) -> Result<CString> {
        if key.len() != 64
            || !key
                .bytes()
                .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        {
            bail!("invalid cache key");
        }
        Ok(CString::new(format!("{key}.entry"))?)
    }

    /// The cached value, or `None` on a miss or a damaged entry (which is removed).
    pub fn get(&self, key: &str) -> Option<Vec<u8>> {
        let name = Self::name(key).ok()?;
        let fd = unsafe {
            libc::openat(
                self.dir.as_raw_fd(),
                name.as_ptr(),
                libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
            )
        };
        if fd < 0 {
            return None;
        }
        let file = unsafe { File::from_raw_fd(fd) };
        let mut bytes = Vec::new();
        let ok = file.metadata().is_ok_and(|m| m.is_file())
            && file
                .take((MAX_ENTRY + 66) as u64)
                .read_to_end(&mut bytes)
                .is_ok()
            && bytes.len() >= 65
            && bytes[64] == b'\n'
            && bytes[..64] == *format!("{:x}", Sha256::digest(&bytes[65..])).as_bytes();
        if !ok {
            unsafe { libc::unlinkat(self.dir.as_raw_fd(), name.as_ptr(), 0) };
            return None;
        }
        Some(bytes.split_off(65))
    }

    pub fn put(&self, key: &str, value: &[u8]) -> Result<()> {
        if value.len() > MAX_ENTRY {
            return Ok(());
        }
        let name = Self::name(key)?;
        files::write(&self.dir, name.to_str()?, value)?;
        Ok(())
    }

    /// Removes the oldest entries (by modification time) until the cache fits its
    /// budget. Order among entries only affects what is recomputed, never results.
    pub fn trim(&self) -> Result<()> {
        let mut entries = Vec::new();
        let mut total = 0u64;
        for name in files::entries(&self.dir)? {
            if !name.ends_with(".entry") {
                continue;
            }
            let c = CString::new(name.as_str())?;
            let mut stat: libc::stat = unsafe { std::mem::zeroed() };
            if unsafe {
                libc::fstatat(
                    self.dir.as_raw_fd(),
                    c.as_ptr(),
                    &mut stat,
                    libc::AT_SYMLINK_NOFOLLOW,
                )
            } == 0
            {
                total += stat.st_size as u64;
                entries.push((
                    (stat.st_mtime, stat.st_mtime_nsec),
                    name,
                    stat.st_size as u64,
                ));
            }
        }
        entries.sort();
        for (_, name, size) in entries {
            if total <= self.budget {
                break;
            }
            let c = CString::new(name)?;
            unsafe { libc::unlinkat(self.dir.as_raw_fd(), c.as_ptr(), 0) };
            total -= size;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hits_are_bound_to_their_inputs_and_damage_is_a_miss() {
        let temp = tempfile::tempdir().unwrap();
        let cache = Cache::open(&temp.path().join("cache"), DEFAULT_BUDGET).unwrap();
        let adapter = Versioned {
            id: "compose".into(),
            version: 1,
        };
        let profile = Versioned {
            id: "default".into(),
            version: 1,
        };
        let k = key(&[1; 32], b"compose.yml", &adapter, &profile);
        assert!(cache.get(&k).is_none());
        cache.put(&k, b"facts").unwrap();
        assert_eq!(cache.get(&k).as_deref(), Some(&b"facts"[..]));
        for other in [
            key(&[2; 32], b"compose.yml", &adapter, &profile),
            key(&[1; 32], b"other.yml", &adapter, &profile),
            key(
                &[1; 32],
                b"compose.yml",
                &Versioned {
                    id: "compose".into(),
                    version: 2,
                },
                &profile,
            ),
            key(
                &[1; 32],
                b"compose.yml",
                &adapter,
                &Versioned {
                    id: "default".into(),
                    version: 2,
                },
            ),
        ] {
            assert_ne!(other, k);
            assert!(cache.get(&other).is_none());
        }
        let path = temp.path().join("cache").join(format!("{k}.entry"));
        let mut bytes = std::fs::read(&path).unwrap();
        let last = bytes.len() - 1;
        bytes[last] ^= 1;
        std::fs::write(&path, bytes).unwrap();
        assert!(cache.get(&k).is_none());
        assert!(!path.exists(), "a damaged entry is removed");
        assert!(cache.get("../escape").is_none() && cache.put("../escape", b"x").is_err());
    }

    #[test]
    fn trim_keeps_the_cache_within_its_budget() {
        let temp = tempfile::tempdir().unwrap();
        let cache = Cache::open(&temp.path().join("cache"), 4096).unwrap();
        let profile = Versioned {
            id: "default".into(),
            version: 1,
        };
        for i in 0..10u8 {
            let k = key(
                &[i; 32],
                b"f",
                &Versioned {
                    id: "a".into(),
                    version: 1,
                },
                &profile,
            );
            cache.put(&k, &[i; 1000]).unwrap();
        }
        cache.trim().unwrap();
        let total: u64 = std::fs::read_dir(temp.path().join("cache"))
            .unwrap()
            .flatten()
            .map(|e| e.metadata().unwrap().len())
            .sum();
        assert!(total <= 4096, "{total}");
    }
}
