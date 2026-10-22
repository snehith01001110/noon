//! Git LFS files checked without running Git LFS (LF1). A review reads files with
//! configured filters switched off, so a working-tree LFS file is compared with
//! its pointer blob and looks modified whenever Git's stat cache is stale for
//! it. The pointer names the content's size and SHA-256; comparing those with
//! the working-tree file needs no configured program.
use anyhow::{bail, Result};
use sha2::{Digest, Sha256};
use std::{
    collections::{HashMap, VecDeque},
    fs::File,
    io::{Read, Seek, SeekFrom},
    os::unix::fs::MetadataExt,
    path::PathBuf,
    sync::{Mutex, OnceLock, PoisonError},
    time::Instant,
};

/// The largest blob git-lfs itself reads as a pointer.
pub const POINTER_LIMIT: u64 = 1024;
/// Digests kept across reviews, oldest dropped first.
const CACHE_ENTRIES: usize = 4096;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Pointer {
    pub oid: [u8; 32],
    pub size: u64,
}

/// A pointer exactly as git-lfs writes one: the version line, `oid
/// sha256:<64 lowercase hex>` and `size <n>`, each ending in LF, nothing else.
/// Extension keys or any other layout leave the file unverified.
pub fn parse_pointer(blob: &[u8]) -> Option<Pointer> {
    if blob.len() as u64 > POINTER_LIMIT {
        return None;
    }
    let text = std::str::from_utf8(blob).ok()?;
    // Not the pre-1.0 `hawser.github.com` line: Git LFS rewrites such a pointer
    // on the next `git add`, so its file would change in Git's eyes.
    let rest = text.strip_prefix("version https://git-lfs.github.com/spec/v1\n")?;
    let (hex, rest) = rest.strip_prefix("oid sha256:")?.split_once('\n')?;
    let size = rest.strip_prefix("size ")?.strip_suffix('\n')?;
    if hex.len() != 64 || !hex.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return None;
    }
    if size.is_empty()
        || !size.bytes().all(|b| b.is_ascii_digit())
        || (size.len() > 1 && size.starts_with('0'))
    {
        return None;
    }
    let mut oid = [0u8; 32];
    for (i, byte) in oid.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&hex[2 * i..2 * i + 2], 16).ok()?;
    }
    Some(Pointer {
        oid,
        size: size.parse().ok()?,
    })
}

/// The file's identity and the times that change with its content.
#[derive(Clone, Copy, PartialEq, Eq)]
struct Stamp {
    device: u64,
    inode: u64,
    size: u64,
    modified: (i64, i64),
    changed: (i64, i64),
}
impl Stamp {
    fn of(m: &std::fs::Metadata) -> Self {
        Self {
            device: m.dev(),
            inode: m.ino(),
            size: m.size(),
            modified: (m.mtime(), m.mtime_nsec()),
            changed: (m.ctime(), m.ctime_nsec()),
        }
    }
}

/// (workspace root, raw path) → how far the file, as it was stamped, is hashed.
type Key = (PathBuf, Vec<u8>);
/// A file too large to hash within one review continues in the next, so a big
/// file is read once per change, however many reviews it takes.
#[derive(Clone)]
enum Progress {
    Done([u8; 32]),
    Partial(Sha256, u64),
}
#[derive(Default)]
struct Cache {
    entries: HashMap<Key, (Stamp, Progress)>,
    order: VecDeque<Key>,
}
impl Cache {
    fn insert(&mut self, key: Key, stamp: Stamp, progress: Progress) {
        if let Some(entry) = self.entries.get_mut(&key) {
            *entry = (stamp, progress);
            return;
        }
        while self.entries.len() >= CACHE_ENTRIES {
            match self.order.pop_front() {
                Some(old) => {
                    self.entries.remove(&old);
                }
                None => break,
            }
        }
        self.order.push_back(key.clone());
        self.entries.insert(key, (stamp, progress));
    }
}
fn cache() -> &'static Mutex<Cache> {
    static CACHE: OnceLock<Mutex<Cache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(Cache::default()))
}

/// Whether the open regular `file` holds exactly the pointer's content. A size
/// that differs answers at once; otherwise the file is hashed, once per change
/// of its stamp (the app asks every few seconds). Fails on cancellation or a
/// file that changes while it is read; at `deadline` it keeps its progress for
/// the next call and fails.
pub fn matches(file: &mut File, key: Key, pointer: &Pointer, deadline: Instant) -> Result<bool> {
    let stamp = Stamp::of(&file.metadata()?);
    if stamp.size != pointer.size {
        return Ok(false);
    }
    let saved = cache()
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .entries
        .get(&key)
        .filter(|(saved, _)| *saved == stamp)
        .map(|(_, progress)| progress.clone());
    let (mut hash, mut count) = match saved {
        Some(Progress::Done(digest)) => return Ok(digest == pointer.oid),
        Some(Progress::Partial(hash, count)) => {
            file.seek(SeekFrom::Start(count))?;
            (hash, count)
        }
        None => (Sha256::new(), 0),
    };
    let mut buffer = vec![0u8; 64 * 1024];
    loop {
        crate::inspection::check_cancelled()?;
        if Instant::now() >= deadline {
            cache()
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .insert(key, stamp, Progress::Partial(hash, count));
            bail!("Git LFS check ran out of time; it continues next time");
        }
        let n = file.read(&mut buffer)?;
        if n == 0 {
            break;
        }
        count += n as u64;
        if count > stamp.size {
            bail!("File grew while it was checked");
        }
        hash.update(&buffer[..n]);
    }
    if count != stamp.size || Stamp::of(&file.metadata()?) != stamp {
        bail!("File changed while it was checked");
    }
    let digest: [u8; 32] = hash.finalize().into();
    cache()
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .insert(key, stamp, Progress::Done(digest));
    Ok(digest == pointer.oid)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    fn pointer_text(content: &[u8]) -> String {
        format!(
            "version https://git-lfs.github.com/spec/v1\noid sha256:{:x}\nsize {}\n",
            Sha256::digest(content),
            content.len()
        )
    }

    #[test]
    fn pointers_parse_only_in_git_lfs_own_layout() {
        let text = pointer_text(b"model weights\n");
        let pointer = parse_pointer(text.as_bytes()).unwrap();
        assert_eq!(pointer.size, 14);
        assert_eq!(
            pointer.oid,
            <[u8; 32]>::from(Sha256::digest(b"model weights\n"))
        );
        let legacy = text.replace("git-lfs.github.com", "hawser.github.com");
        assert!(parse_pointer(legacy.as_bytes()).is_none());
        let hex = format!("{:x}", Sha256::digest(b"x"));
        for bad in [
            format!("version https://git-lfs.github.com/spec/v1\nsize 1\noid sha256:{hex}\n"),
            format!("version https://git-lfs.github.com/spec/v1\noid sha256:{hex}\nsize 1\next-0-foo sha256:{hex}\n"),
            format!("version https://git-lfs.github.com/spec/v1\noid sha256:{hex}\n"),
            format!("version https://git-lfs.github.com/spec/v1\noid sha256:{}\nsize 1\n", hex.to_uppercase()),
            format!("version https://git-lfs.github.com/spec/v1\noid sha256:{}\nsize 1\n", &hex[1..]),
            format!("version https://git-lfs.github.com/spec/v1\noid sha256:{hex}\nsize 01\n"),
            format!("version https://git-lfs.github.com/spec/v1\noid sha256:{hex}\nsize 1"),
            format!("version https://git-lfs.github.com/spec/v1\r\noid sha256:{hex}\r\nsize 1\r\n"),
            format!("version https://example.com/spec/v1\noid sha256:{hex}\nsize 1\n"),
            format!("{}{}", pointer_text(b"x"), " ".repeat(1024)),
            "plain text\n".to_owned(),
        ] {
            assert!(parse_pointer(bad.as_bytes()).is_none(), "{bad:?}");
        }
    }

    #[test]
    fn content_is_hashed_once_per_change_and_compared_with_the_pointer() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.bin");
        let content = vec![7u8; 200_000];
        std::fs::write(&path, &content).unwrap();
        let pointer = parse_pointer(pointer_text(&content).as_bytes()).unwrap();
        let key = (dir.path().to_path_buf(), b"model.bin".to_vec());
        let deadline = || Instant::now() + Duration::from_secs(10);
        let check = || {
            matches(
                &mut File::open(&path).unwrap(),
                key.clone(),
                &pointer,
                deadline(),
            )
        };
        assert!(check().unwrap(), "the same bytes match");
        assert!(
            matches!(
                cache().lock().unwrap().entries.get(&key),
                Some((_, Progress::Done(_)))
            ),
            "the digest is kept for the next refresh"
        );
        assert!(check().unwrap(), "answered from the cache");
        // Same size, one byte different: a real change, hashed again.
        let mut edited = content.clone();
        edited[100] = 8;
        std::fs::write(&path, &edited).unwrap();
        assert!(!check().unwrap());
        // A different size answers without reading.
        std::fs::write(&path, b"short").unwrap();
        assert!(!check().unwrap());
        // Restored bytes (new times) match again.
        std::fs::write(&path, &content).unwrap();
        assert!(check().unwrap());
        // A passed deadline fails rather than guessing, and keeps its progress.
        std::fs::write(&path, &edited).unwrap();
        let late = matches(
            &mut File::open(&path).unwrap(),
            key.clone(),
            &pointer,
            Instant::now(),
        );
        assert!(late.is_err());
        assert!(matches!(
            cache().lock().unwrap().entries.get(&key),
            Some((_, Progress::Partial(_, 0)))
        ));
        assert!(!check().unwrap(), "finished on the next call");
    }

    #[test]
    fn a_check_cut_off_by_its_deadline_continues_where_it_stopped() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("big.bin");
        let content: Vec<u8> = (0..300_000u32).map(|i| (i % 251) as u8).collect();
        std::fs::write(&path, &content).unwrap();
        let pointer = parse_pointer(pointer_text(&content).as_bytes()).unwrap();
        let key = (dir.path().to_path_buf(), b"big.bin".to_vec());
        // As if an earlier review hashed the first 100,000 bytes and ran out of time.
        let stamp = Stamp::of(&std::fs::metadata(&path).unwrap());
        let mut hash = Sha256::new();
        hash.update(&content[..100_000]);
        cache()
            .lock()
            .unwrap()
            .insert(key.clone(), stamp, Progress::Partial(hash, 100_000));
        let deadline = Instant::now() + Duration::from_secs(10);
        assert!(matches(
            &mut File::open(&path).unwrap(),
            key.clone(),
            &pointer,
            deadline
        )
        .unwrap());
        // Wrong saved progress proves the resume is used: the answer is then a mismatch.
        std::fs::write(&path, &content).unwrap();
        let stamp = Stamp::of(&std::fs::metadata(&path).unwrap());
        cache().lock().unwrap().insert(
            key.clone(),
            stamp,
            Progress::Partial(Sha256::new(), 100_000),
        );
        assert!(!matches(&mut File::open(&path).unwrap(), key, &pointer, deadline).unwrap());
    }
}
