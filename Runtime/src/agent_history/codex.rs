//! Codex's live and archived rollout headers, including compressed rollouts.
use super::{entries, header, ignore_missing, names_workspace, regular, same_file};
use crate::ids::Uuid;
use anyhow::{ensure, Result};
use std::{
    collections::HashSet,
    fs::{self, File},
    io::{self, BufReader},
    os::fd::AsRawFd,
    path::{Path, PathBuf},
};

struct Rollout {
    file: PathBuf,
    id: Uuid,
    thread: Uuid,
    base: Option<Uuid>,
    owned: bool,
}

fn try_lock(file: &File) -> io::Result<()> {
    // SAFETY: the caller keeps the descriptor open for the lifetime of the lock.
    if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

pub(super) fn remove(home: &Path, workspaces: &[PathBuf]) -> Result<bool> {
    let coordination = home.join("thread-writer-locks/.coordination.lock");
    // Recent Codex versions take this lock when opening writers or
    // publishing compression. Hold it through inspection and removal.
    let coordination = regular(&coordination)?;
    if let Some(file) = &coordination {
        try_lock(file)?;
    }
    let mut rollouts = Vec::new();
    let unknown_live = scan(&home.join("sessions"), workspaces, 3, &mut rollouts)?;
    let unknown_archived = scan(
        &home.join("archived_sessions"),
        workspaces,
        0,
        &mut rollouts,
    )?;
    if unknown_live || unknown_archived {
        // An unreadable rollout can still refer to a file we recognize.
        return Ok(true);
    }

    let mut retained: HashSet<_> = rollouts.iter().filter(|r| !r.owned).map(|r| r.id).collect();
    loop {
        let count = retained.len();
        let bases: Vec<_> = rollouts
            .iter()
            .filter(|r| retained.contains(&r.id))
            .filter_map(|r| r.base)
            .collect();
        retained.extend(bases);
        if count == retained.len() {
            break;
        }
    }
    for rollout in rollouts
        .iter()
        .filter(|r| r.owned && !retained.contains(&r.id))
    {
        let writer = home
            .join("thread-writer-locks")
            .join(format!("{}.lock", rollout.thread));
        let writer = regular(&writer)?;
        if let Some(writer) = &writer {
            try_lock(writer)?;
        }
        let Some(file) = regular(&rollout.file)? else {
            continue;
        };
        let Some(current) = read_rollout(&rollout.file, &file, workspaces)? else {
            continue;
        };
        ensure!(
            current.owned
                && current.thread == rollout.thread
                && current.id == rollout.id
                && same_file(&rollout.file, &file)?,
            "A Codex session changed during cleanup"
        );
        ignore_missing(fs::remove_file(&rollout.file))?;
    }
    Ok(rollouts.iter().any(|r| r.owned && retained.contains(&r.id)))
}

fn scan(root: &Path, workspaces: &[PathBuf], levels: u8, found: &mut Vec<Rollout>) -> Result<bool> {
    let mut unknown = false;
    for item in entries(root)?.into_iter().flatten() {
        let item = item?;
        let path = item.path();
        let name = item.file_name();
        let name = name.to_string_lossy();
        if levels != 0 && item.file_type()?.is_dir() && name.bytes().all(|n| n.is_ascii_digit()) {
            unknown |= scan(&path, workspaces, levels - 1, found)?;
        } else if file_id(&path).is_some() {
            if let Some(file) = regular(&path)? {
                match read_rollout(&path, &file, workspaces) {
                    Ok(Some(rollout)) => found.push(rollout),
                    Ok(None) | Err(_) => unknown = true,
                }
            }
        }
    }
    Ok(unknown)
}

fn file_id(path: &Path) -> Option<Uuid> {
    let name = path.file_name()?.to_str()?.strip_prefix("rollout-")?;
    let base = name
        .strip_suffix(".jsonl.zst")
        .or_else(|| name.strip_suffix(".jsonl"))?;
    let id = base.get(base.len().checked_sub(36)?..)?;
    Uuid::parse_str(id).ok()
}

fn read_rollout(path: &Path, file: &File, workspaces: &[PathBuf]) -> Result<Option<Rollout>> {
    let Some(id) = file_id(path) else {
        return Ok(None);
    };
    let row = if path.extension().is_some_and(|extension| extension == "zst") {
        let decoder = ruzstd::decoding::StreamingDecoder::new(file)?;
        header(&mut BufReader::new(decoder))?
    } else {
        header(&mut BufReader::new(file))?
    };
    let Some(row) = row.filter(|row| row["type"] == "session_meta") else {
        return Ok(None);
    };
    let meta = &row["payload"];
    let thread = meta["id"]
        .as_str()
        .and_then(|id| Uuid::parse_str(id).ok())
        .unwrap_or(id);
    let base = meta["history_base"]["thread_id"]
        .as_str()
        .and_then(|id| Uuid::parse_str(id).ok());
    Ok(Some(Rollout {
        file: path.to_owned(),
        id,
        thread,
        base,
        owned: names_workspace(&meta["cwd"], workspaces),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_second_writer_is_refused_until_the_existing_lock_closes() -> Result<()> {
        let folder = tempfile::tempdir()?;
        let path = folder.path().join("writer.lock");
        let owner = File::create(&path)?;
        let contender = File::open(&path)?;
        try_lock(&owner)?;
        assert_eq!(
            try_lock(&contender).unwrap_err().kind(),
            io::ErrorKind::WouldBlock
        );
        drop(owner);
        try_lock(&contender)?;
        Ok(())
    }

    #[test]
    fn removes_compressed_rollouts_unless_another_conversation_needs_them() -> Result<()> {
        let home = tempfile::tempdir()?;
        let archived = home.path().join("archived_sessions");
        fs::create_dir(&archived)?;
        let id = Uuid::new_v4();
        let mine = archived.join(format!("rollout-{id}.jsonl.zst"));
        let other = archived.join(format!("rollout-{}.jsonl", Uuid::new_v4()));
        // zstd-compressed session header with cwd /fixture/task.
        fs::write(
            &mine,
            [
                40, 181, 47, 253, 4, 88, 209, 1, 0, 123, 34, 116, 121, 112, 101, 34, 58, 34, 115,
                101, 115, 115, 105, 111, 110, 95, 109, 101, 116, 97, 34, 44, 34, 112, 97, 121, 108,
                111, 97, 100, 34, 58, 123, 34, 99, 119, 100, 34, 58, 34, 47, 102, 105, 120, 116,
                117, 114, 101, 47, 116, 97, 115, 107, 34, 125, 125, 10, 166, 252, 170, 183,
            ],
        )?;
        fs::write(
            &other,
            serde_json::to_vec(&serde_json::json!({
                "type":"session_meta",
                "payload":{"cwd":"/fixture/task-elsewhere","history_base":{"thread_id":id.to_string()}},
            }))?,
        )?;
        let workspaces = [PathBuf::from("/fixture/task")];
        assert!(remove(home.path(), &workspaces)?);
        assert!(mine.exists());
        assert!(other.exists());
        fs::write(&other, b"unreadable")?;
        assert!(remove(home.path(), &workspaces)?);
        assert!(mine.exists());
        fs::remove_file(other)?;
        assert!(!remove(home.path(), &workspaces)?);
        assert!(!mine.exists());
        Ok(())
    }
}
