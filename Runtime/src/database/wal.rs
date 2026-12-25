//! The database's retained write-ahead log and sidecar checks, read before a
//! database is opened (moved from database.rs, N9's size limit).
use anyhow::{bail, Context, Result};
use std::{
    fs::{File, OpenOptions},
    io::Read,
    os::unix::fs::{FileExt, MetadataExt, OpenOptionsExt},
    path::Path,
    time::{Duration, Instant},
};

fn wal_checksum(bytes: &[u8], big_endian: bool, state: &mut [u32; 2]) {
    for words in bytes.chunks_exact(8) {
        let word = |bytes: &[u8]| {
            let bytes = bytes.try_into().expect("four-byte WAL word");
            if big_endian {
                u32::from_be_bytes(bytes)
            } else {
                u32::from_le_bytes(bytes)
            }
        };
        state[0] = state[0]
            .wrapping_add(word(&words[..4]))
            .wrapping_add(state[1]);
        state[1] = state[1]
            .wrapping_add(word(&words[4..]))
            .wrapping_add(state[0]);
    }
}

struct WalCommitHint {
    frame: u32,
    pages: u32,
    checksum: [u32; 2],
    /// The frames already copied into the main file, which is newer than a log
    /// that ends before them.
    copied: u32,
}

fn wal_commit_hint(path: &Path, header: &[u8; 32]) -> Result<Option<WalCommitHint>> {
    let shm = path.with_file_name(format!(
        "{}-shm",
        path.file_name()
            .context("database filename missing")?
            .to_string_lossy()
    ));
    let mut file = match OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
        .open(shm)
    {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error).context("read retained WAL index; data preserved"),
    };
    if !file.metadata()?.is_file() {
        bail!("Retained WAL index is not regular; data preserved");
    }
    let mut copies = [0; 100];
    if let Err(error) = file.read_exact(&mut copies) {
        if error.kind() == std::io::ErrorKind::UnexpectedEof {
            return Ok(None);
        }
        return Err(error).context("read retained WAL index header; data preserved");
    }
    // SQLite's index is only an optional hint when both native-endian copies
    // agree, their checksum/version match, and they describe this exact epoch.
    let h = &copies[..48];
    let word =
        |bytes: &[u8]| u32::from_ne_bytes(bytes.try_into().expect("four-byte WAL index field"));
    let size = u16::from_ne_bytes(h[14..16].try_into().expect("two-byte WAL index field"));
    let size = if size == 1 { 65536 } else { u32::from(size) };
    let mut checksum = [0, 0];
    wal_checksum(&h[..40], cfg!(target_endian = "big"), &mut checksum);
    if h != &copies[48..96]
        || word(&h[..4]) != 3_007_000
        || h[12] != 1
        || h[13] != header[3] & 1
        || h[32..40] != header[16..24]
        || size != u32::from_be_bytes(header[8..12].try_into().expect("WAL page size"))
        || checksum != [word(&h[40..44]), word(&h[44..48])]
    {
        return Ok(None);
    }
    Ok(Some(WalCommitHint {
        frame: word(&h[16..20]),
        pages: word(&h[20..24]),
        checksum: [word(&h[24..28]), word(&h[28..32])],
        copied: word(&copies[96..]),
    }))
}

/// Whether a frame's salts are another epoch's, or were never written: both words
/// differ. One word alone differing is damage to a frame of this epoch.
fn other_epoch(salts: &[u8], header: &[u8; 32]) -> bool {
    salts[..4] != header[16..20] && salts[4..] != header[20..24]
}

/// Where a log may end short of what its index claims, or of a commit it doesn't know.
struct Ending<'a> {
    header: &'a [u8; 32],
    frame_size: usize,
    /// The last frame the index claims (0 without a usable index) and the last one
    /// copied into the main file.
    claimed: u64,
    copied: u64,
    complete_frames: u64,
    deadline: Instant,
}

impl Ending<'_> {
    /// Whether the log ends before frame `lost`, which isn't whole: nothing after it is
    /// of this epoch (past the claimed frames only commits count: a rolled-back
    /// transaction leaves others). A power loss leaves this: the log is reused after a
    /// checkpoint, so older frames show where its last ones were lost. Never before a
    /// frame the main file already has: older pages would be laid over newer ones.
    fn before(&self, file: &File, lost: u64) -> Result<bool> {
        if lost <= self.copied {
            return Ok(false);
        }
        // A frame's commit marker, then its salts.
        let mut fields = [0; 12];
        for index in lost + 1..=self.complete_frames {
            if Instant::now() >= self.deadline {
                bail!("Retained WAL verification deadline exceeded; data preserved");
            }
            file.read_exact_at(&mut fields, 32 + (index - 1) * self.frame_size as u64 + 4)
                .context("retained WAL changed during verification; data preserved")?;
            if !other_epoch(&fields[4..], self.header)
                && (index <= self.claimed || fields[..4] != [0; 4])
            {
                return Ok(false);
            }
        }
        Ok(true)
    }
}

pub(super) fn validate_retained_wal(path: &Path) -> Result<()> {
    let wal = path.with_file_name(format!(
        "{}-wal",
        path.file_name()
            .context("database filename missing")?
            .to_string_lossy()
    ));
    let mut file = match OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
        .open(&wal)
    {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error).context("read retained WAL; data preserved"),
    };
    let metadata = file.metadata()?;
    if !metadata.is_file() {
        bail!("Retained WAL is not regular; data preserved");
    }
    if metadata.len() == 0 {
        return Ok(());
    }
    if metadata.len() < 32 {
        bail!("Retained WAL header truncated; data preserved");
    }
    let mut header = [0; 32];
    file.read_exact(&mut header)
        .context("retained WAL header truncated; data preserved")?;
    let word = |bytes: &[u8]| u32::from_be_bytes(bytes.try_into().expect("four-byte WAL field"));
    let magic = word(&header[..4]);
    let page_size = word(&header[8..12]);
    if !matches!(magic, 0x377f0682 | 0x377f0683)
        || word(&header[4..8]) != 3_007_000
        || !(512..=65536).contains(&page_size)
        || !page_size.is_power_of_two()
    {
        bail!("Retained WAL header is invalid or unsupported; data preserved");
    }
    let big_endian = magic & 1 != 0;
    let mut checksum = [0, 0];
    wal_checksum(&header[..24], big_endian, &mut checksum);
    if checksum != [word(&header[24..28]), word(&header[28..32])] {
        bail!("Retained WAL header checksum failed; data preserved");
    }
    // Follow the bundled SQLite WAL format, with at most one 64KiB page in
    // memory and a five-second scan budget. Incomplete crash tails, prior-salt
    // reset tails and same-salt uncommitted rollback tails remain normal.
    // With a usable index, damage before its commit boundary is refused.
    // The index isn't durable: a power loss while tasks were writing leaves it
    // torn, stale, or newer than a log that lost its last frames. Without a usable
    // one, the WAL ends where SQLite's own recovery ends it, at the first
    // older-salt frame or checksum break. With one, it also ends where the
    // log lost claimed frames, or a commit the index doesn't know was torn, and
    // nothing of this epoch follows (`Ending`); the last frame claimed, broken
    // with nothing missing after it, is damage. SQLite
    // rebuilds the index as the first to open it, and the check of the whole
    // database (`database_check`) judges the result after opening.
    let deadline = Instant::now() + Duration::from_secs(5);
    let frame_size = page_size as usize + 24;
    let mut frame = vec![0; frame_size];
    let mut invalid_prefix = false;
    let complete_frames = (metadata.len() - 32) / frame_size as u64;
    let committed = wal_commit_hint(path, &header)?;
    let claimed = committed.as_ref().map_or(0, |hint| u64::from(hint.frame));
    let ends = Ending {
        header: &header,
        frame_size,
        claimed,
        copied: committed.as_ref().map_or(0, |hint| u64::from(hint.copied)),
        complete_frames,
        deadline,
    };
    if complete_frames < claimed && !ends.before(&file, complete_frames + 1)? {
        bail!("Retained WAL committed frames are missing; data preserved");
    }
    for index in 1..=complete_frames {
        if Instant::now() >= deadline {
            bail!("Retained WAL verification deadline exceeded; data preserved");
        }
        file.read_exact(&mut frame)
            .context("retained WAL changed during verification; data preserved")?;
        if frame[8..16] != header[16..24] {
            if index <= claimed
                && !(other_epoch(&frame[8..16], &header) && ends.before(&file, index)?)
            {
                bail!("Retained WAL epoch changed before verified commit boundary; data preserved");
            }
            break;
        }
        let whole_so_far = !invalid_prefix;
        invalid_prefix |= word(&frame[..4]) == 0;
        wal_checksum(&frame[..8], big_endian, &mut checksum);
        wal_checksum(&frame[24..], big_endian, &mut checksum);
        invalid_prefix |= checksum != [word(&frame[16..20]), word(&frame[20..24])];
        // Rollback can leave complete same-salt spill frames beyond a smaller
        // later commit. Refuse damage through a complete commit marker, while
        // retaining SQLite's normal discard of an uncommitted trailing suffix.
        if invalid_prefix {
            match &committed {
                None => break,
                // Torn where the lost frames begin (frames straddle disk blocks), or as
                // the power went during a commit after the last one claimed.
                Some(_)
                    if whole_so_far
                        && index != claimed
                        && (index < claimed || word(&frame[4..8]) != 0)
                        && ends.before(&file, index)? =>
                {
                    break
                }
                Some(hint) if word(&frame[4..8]) != 0 || index <= u64::from(hint.frame) => {
                    bail!("Retained WAL committed-frame checksum failed; data preserved");
                }
                Some(_) => {}
            }
        }
        if let Some(hint) = &committed {
            if index == u64::from(hint.frame)
                && (word(&frame[4..8]) != hint.pages || checksum != hint.checksum)
            {
                bail!("Retained WAL contradicts verified commit boundary; data preserved");
            }
        }
    }
    let named = std::fs::symlink_metadata(wal)?;
    if !named.is_file()
        || named.dev() != metadata.dev()
        || named.ino() != metadata.ino()
        || named.len() != metadata.len()
    {
        bail!("Retained WAL changed during verification; data preserved");
    }
    Ok(())
}

pub(super) fn has_retained_sidecars(path: &Path) -> Result<bool> {
    for suffix in ["-wal", "-shm"] {
        let sidecar = path.with_file_name(format!(
            "{}{suffix}",
            path.file_name()
                .context("database filename missing")?
                .to_string_lossy()
        ));
        match std::fs::symlink_metadata(sidecar) {
            Ok(metadata) if !metadata.is_file() || metadata.len() > 0 => return Ok(true),
            Ok(_) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => {
                return Err(error)
                    .context("read retained database sidecar metadata; data preserved")
            }
        }
    }
    Ok(false)
}
