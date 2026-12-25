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
    let mut copies = [0; 96];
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
    if h != &copies[48..]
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
    }))
}

/// Whether a frame's salts are another epoch's, or were never written: both words
/// differ. One word alone differing is damage to a frame of this epoch.
fn other_epoch(salts: &[u8], header: &[u8; 32]) -> bool {
    salts[..4] != header[16..20] && salts[4..] != header[20..24]
}

/// Whether the log ends before frame `from`: none of the frames from there to `last`
/// is of this epoch. A power loss leaves this under a newer index: the log is
/// reused after a checkpoint, so where its last frames were lost older ones show.
fn lost_from(
    file: &File,
    header: &[u8; 32],
    frame_size: usize,
    from: u64,
    last: u64,
    deadline: Instant,
) -> Result<bool> {
    let mut salts = [0; 8];
    for index in from..=last {
        if Instant::now() >= deadline {
            bail!("Retained WAL verification deadline exceeded; data preserved");
        }
        file.read_exact_at(&mut salts, 32 + (index - 1) * frame_size as u64 + 8)
            .context("retained WAL changed during verification; data preserved")?;
        if !other_epoch(&salts, header) {
            return Ok(false);
        }
    }
    Ok(true)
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
    // older-salt frame or checksum break. With one that claims frames the log
    // lost (nothing of this epoch from there on), it ends there too; the last
    // frame claimed, broken with nothing missing after it, is damage. SQLite
    // rebuilds the index as the first to open it, and the check of the whole
    // database (`database_check`) judges the result after opening.
    let deadline = Instant::now() + Duration::from_secs(5);
    let frame_size = page_size as usize + 24;
    let mut frame = vec![0; frame_size];
    let mut invalid_prefix = false;
    let complete_frames = (metadata.len() - 32) / frame_size as u64;
    let committed = wal_commit_hint(path, &header)?;
    let claimed = committed.as_ref().map_or(0, |hint| u64::from(hint.frame));
    let lost_after = |file: &File, index: u64| {
        let last = claimed.min(complete_frames);
        lost_from(file, &header, frame_size, index + 1, last, deadline)
    };
    for index in 1..=complete_frames {
        if Instant::now() >= deadline {
            bail!("Retained WAL verification deadline exceeded; data preserved");
        }
        file.read_exact(&mut frame)
            .context("retained WAL changed during verification; data preserved")?;
        if frame[8..16] != header[16..24] {
            if index <= claimed
                && !(other_epoch(&frame[8..16], &header) && lost_after(&file, index)?)
            {
                bail!("Retained WAL epoch changed before verified commit boundary; data preserved");
            }
            break;
        }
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
                // Torn where the lost frames begin (frames straddle disk blocks).
                Some(_) if index < claimed && lost_after(&file, index)? => break,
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
