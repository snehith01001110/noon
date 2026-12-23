//! PV2: `files.bytes`: one piece of a file's bytes, for what the app draws
//! itself (a PDF, a large picture), also from an SSH host. `files.read`'s rules
//! hold: no link followed, only a regular file opened, nothing named `.git`,
//! nothing written. The pieces of one file are tied by `version`, so a file
//! changed between two of them is never put together from both.
use crate::files::{self, FileStamp, Root};
use anyhow::{bail, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::{
    fs::File,
    os::unix::fs::FileExt,
    path::Path,
    time::{Duration, Instant},
};

/// `hello`'s capability for `files.bytes`.
pub const CAPABILITY: &str = "files_bytes_v1";
/// The largest piece; as base64 it stays well under the app's 8 MiB line.
pub const PIECE_LIMIT: u64 = 4 * 1024 * 1024;
/// The largest file sent.
pub const FILE_LIMIT: u64 = 64 * 1024 * 1024;
const SECONDS: u64 = 10;

/// What is asked for: from `offset`, at most `limit` bytes; `version` is an
/// earlier piece's.
pub struct Piece {
    pub offset: u64,
    pub limit: u64,
    pub version: Option<String>,
}

/// A piece of a file of a task's workspace or a project's checkout.
pub fn read(root: Root, id: &str, piece: &Piece) -> Result<Value> {
    let raw = files::decode_id(id)?;
    let git = root.reader(Instant::now() + Duration::from_secs(SECONDS))?;
    read_at(&git.root, id, &raw, piece)
}

/// A piece of a file of the `computer` root (`id` relative to `/`).
pub fn read_computer(id: &str, piece: &Piece) -> Result<Value> {
    let raw = files::decode_id(id)?;
    read_at(Path::new("/"), id, &raw, piece)
}

fn read_at(root: &Path, id: &str, raw: &[u8], piece: &Piece) -> Result<Value> {
    if piece.limit == 0 || piece.limit > PIECE_LIMIT {
        bail!("A piece is 1 to {PIECE_LIMIT} bytes");
    }
    let file = files::open_regular(root, raw)?;
    let before = FileStamp::of(&file.metadata()?);
    let reply = |result: &str| {
        json!({
            "id": id,
            "result": result,
            "size": before.size,
            "stamp": before,
            "version": version(&before),
            "observed_at": crate::protocol::now(),
        })
    };
    if before.size > FILE_LIMIT {
        return Ok(reply("too_large"));
    }
    if piece
        .version
        .as_ref()
        .is_some_and(|v| *v != version(&before))
    {
        return Ok(reply("changed"));
    }
    if piece.offset > before.size {
        bail!("The piece starts past the end of the file");
    }
    let wanted = piece.limit.min(before.size - piece.offset);
    let bytes = read_piece(&file, piece.offset, wanted as usize)?;
    // Written to (or cut short) while it was read: these bytes are of neither.
    if bytes.len() as u64 != wanted || FileStamp::of(&file.metadata()?) != before {
        return Ok(reply("changed"));
    }
    let mut reply = reply("piece");
    reply["offset"] = json!(piece.offset);
    reply["base64"] = json!(STANDARD.encode(&bytes));
    Ok(reply)
}

fn read_piece(file: &File, offset: u64, wanted: usize) -> Result<Vec<u8>> {
    let mut bytes = vec![0; wanted];
    let mut read = 0;
    while read < wanted {
        match file.read_at(&mut bytes[read..], offset + read as u64) {
            Ok(0) => break,
            Ok(count) => read += count,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => {}
            Err(error) => return Err(error.into()),
        }
    }
    bytes.truncate(read);
    Ok(bytes)
}

/// The stamp as one word the app sends back as it came.
fn version(stamp: &FileStamp) -> String {
    files::digest(format!("{stamp:?}").as_bytes())[..32].to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn piece(offset: u64, limit: u64, version: Option<&str>) -> Piece {
        Piece {
            offset,
            limit,
            version: version.map(str::to_owned),
        }
    }
    fn ask(root: &Path, path: &str, wanted: &Piece) -> Result<Value> {
        read_at(root, "id", path.as_bytes(), wanted)
    }
    fn bytes(reply: &Value) -> Vec<u8> {
        STANDARD.decode(reply["base64"].as_str().unwrap()).unwrap()
    }

    #[test]
    fn pieces_make_the_file_and_a_change_between_them_is_told() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let whole: Vec<u8> = (0..1000u32).map(|n| (n % 251) as u8).collect();
        fs::write(root.join("a.pdf"), &whole).unwrap();
        let first = ask(&root, "a.pdf", &piece(0, 600, None)).unwrap();
        assert_eq!(
            (&first["result"], &first["size"]),
            (&json!("piece"), &json!(1000))
        );
        let version = first["version"].as_str().unwrap();
        let second = ask(&root, "a.pdf", &piece(600, 600, Some(version))).unwrap();
        assert_eq!([bytes(&first), bytes(&second)].concat(), whole);
        assert!(bytes(&ask(&root, "a.pdf", &piece(1000, 1, Some(version))).unwrap()).is_empty());
        assert!(ask(&root, "a.pdf", &piece(1001, 1, None)).is_err());
        for limit in [0, PIECE_LIMIT + 1] {
            assert!(ask(&root, "a.pdf", &piece(0, limit, None)).is_err());
        }
        // Replaced by a file of the same size.
        fs::write(root.join("b"), vec![7; 1000]).unwrap();
        fs::rename(root.join("b"), root.join("a.pdf")).unwrap();
        let after = ask(&root, "a.pdf", &piece(600, 600, Some(version))).unwrap();
        assert_eq!(after["result"], "changed");
        assert!(after.get("base64").is_none() && after["version"] != version);
    }

    #[test]
    fn a_file_over_the_limit_sends_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let file = File::create(root.join("big")).unwrap();
        file.set_len(FILE_LIMIT).unwrap();
        assert_eq!(
            ask(&root, "big", &piece(FILE_LIMIT - 1, 9, None)).unwrap()["result"],
            "piece"
        );
        file.set_len(FILE_LIMIT + 1).unwrap();
        let reply = ask(&root, "big", &piece(0, 9, None)).unwrap();
        assert_eq!(reply["result"], "too_large");
        assert!(reply.get("base64").is_none());
    }

    #[test]
    fn links_folders_and_pipes_are_refused() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        fs::create_dir(root.join("folder")).unwrap();
        fs::write(root.join("folder/a"), "x").unwrap();
        std::os::unix::fs::symlink("folder/a", root.join("link")).unwrap();
        std::os::unix::fs::symlink("folder", root.join("linked")).unwrap();
        let pipe = std::ffi::CString::new(root.join("pipe").to_str().unwrap()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(pipe.as_ptr(), 0o600) }, 0);
        for path in ["link", "linked/a", "folder", "pipe", "none"] {
            assert!(ask(&root, path, &piece(0, 9, None)).is_err(), "{path}");
        }
    }
}
