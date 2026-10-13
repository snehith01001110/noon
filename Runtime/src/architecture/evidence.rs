//! `project.architecture.evidence` (SM05): re-reads cited files under the inspection
//! lane. A file is read only if the current inventory still admits it, and only
//! through `O_NOFOLLOW` components from the root descriptor. It must be a bounded
//! regular file whose digest still matches; otherwise the item is `stale` and has no
//! excerpt. Excerpts are cut at 4 KiB, redacted and never persisted.

use super::inventory;
use super::model::Evidence;
use super::text::{decode_path, redact};
use crate::repository_identity::Repository;
use anyhow::Result;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use std::fs::File;
use std::io::Read;
use std::os::unix::io::{AsRawFd, FromRawFd};
use std::time::{Duration, Instant};

const EXCERPT_BYTES: usize = 4096;
const MAX_FILE_BYTES: u64 = 16 * 1024 * 1024;

/// One reply item per proof step, in proof order.
pub fn items(
    identity: &Repository,
    steps: Vec<(Evidence, Option<String>)>,
    next_cursor: Option<String>,
) -> Result<Value> {
    let deadline = Instant::now() + Duration::from_secs(20);
    identity.validate_until(deadline)?;
    let git = inventory::reader(identity.root(), identity.common(), deadline)?;
    let raw: Vec<Vec<u8>> = steps
        .iter()
        .map(|(e, _)| decode_path(&e.path, false).unwrap_or_default())
        .collect();
    // Pathspecs are literal (the reader sets GIT_LITERAL_PATHSPECS=1).
    let wanted: Vec<&str> = raw
        .iter()
        .filter_map(|p| std::str::from_utf8(p).ok())
        .filter(|p| !p.is_empty())
        .collect();
    let admitted: BTreeSet<Vec<u8>> = if wanted.is_empty() {
        BTreeSet::new()
    } else {
        let mut args = vec![
            "-c",
            "core.excludesFile=/dev/null",
            "ls-files",
            "--cached",
            "--others",
            "--exclude-standard",
            "-z",
            "--",
        ];
        args.extend(wanted);
        git.bytes(&args)?
            .split(|b| *b == 0)
            .filter(|p| !p.is_empty())
            .map(<[u8]>::to_vec)
            .collect()
    };
    let root = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_CLOEXEC)
        .open(&git.root)?;
    let mut out = Vec::new();
    for ((evidence, claim), path) in steps.into_iter().zip(raw) {
        let current = if admitted.contains(&path) {
            read(&root, &path)
        } else {
            None
        };
        let mut item = json!({"evidence": serde_json::from_slice::<Value>(&super::canonical::evidence(&evidence).bytes())?});
        if let Some(claim) = claim {
            item["claim"] = json!(claim);
        }
        let fresh = current
            .filter(|bytes| format!("sha256:{:x}", Sha256::digest(bytes)) == evidence.digest);
        match fresh {
            Some(bytes) if evidence.end as usize <= bytes.len() => {
                item["stale"] = json!(false);
                if evidence.end > evidence.start {
                    let (text, truncated) = excerpt(
                        &path,
                        &bytes[evidence.start as usize..evidence.end as usize],
                    );
                    item["excerpt"] = json!(text);
                    item["truncated"] = json!(truncated);
                } else {
                    item["truncated"] = json!(false);
                }
            }
            _ => {
                item["stale"] = json!(true);
                item["truncated"] = json!(false);
            }
        }
        out.push(item);
    }
    let mut reply = json!({"items": out});
    if let Some(cursor) = next_cursor {
        reply["next_cursor"] = json!(cursor);
    }
    Ok(reply)
}

use std::os::unix::fs::OpenOptionsExt;

/// The whole file, if it is a regular file of bounded size reached without links.
fn read(root: &File, path: &[u8]) -> Option<Vec<u8>> {
    let (dir, name) = inventory::parent_of(root, path).ok()?;
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            name.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        return None;
    }
    let file = unsafe { File::from_raw_fd(fd) };
    let metadata = file.metadata().ok()?;
    if !metadata.is_file() || metadata.len() > MAX_FILE_BYTES {
        return None;
    }
    let mut bytes = Vec::new();
    file.take(MAX_FILE_BYTES + 1).read_to_end(&mut bytes).ok()?;
    (bytes.len() as u64 <= MAX_FILE_BYTES).then_some(bytes)
}

/// Removes PEM material: each `-----BEGIN …-----` through its `-----END …-----`,
/// an unterminated BEGIN through the end, and, when the excerpt starts inside a
/// block (an END with no BEGIN before it), everything up to that END line.
fn without_pem(text: &str) -> String {
    let mut rest = text;
    let mut out = String::new();
    if let Some(end) = rest.find("-----END ") {
        if rest.find("-----BEGIN ").is_none_or(|begin| begin > end) {
            let after = end + "-----END ".len();
            let close = rest[after..]
                .find("-----")
                .map_or(rest.len(), |i| after + i + 5);
            out.push_str("<redacted>");
            rest = &rest[close..];
        }
    }
    while let Some(start) = rest.find("-----BEGIN ") {
        out.push_str(&rest[..start]);
        match rest[start..].find("-----END ") {
            Some(end) => {
                let after = start + end + "-----END ".len();
                let close = rest[after..]
                    .find("-----")
                    .map_or(rest.len(), |i| after + i + 5);
                out.push_str("<redacted>");
                rest = &rest[close..];
            }
            None => {
                out.push_str("<redacted>");
                rest = "";
            }
        }
    }
    out.push_str(rest);
    out
}

/// `.env` excerpts show only the names of assignments (`KEY=<redacted>`, keeping a
/// leading `export`). Comments, continuation lines and anything else are dropped.
fn env_keys(text: &str) -> String {
    text.lines()
        .filter_map(|line| {
            let trimmed = line.trim_start();
            let body = trimmed.strip_prefix("export ").unwrap_or(trimmed);
            let (key, _) = body.split_once('=')?;
            let key = key.trim_end();
            let valid = key
                .bytes()
                .next()
                .is_some_and(|b| b.is_ascii_alphabetic() || b == b'_')
                && key
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'));
            valid.then(|| {
                format!(
                    "{}{key}=<redacted>",
                    if body.len() < trimmed.len() {
                        "export "
                    } else {
                        ""
                    }
                )
            })
        })
        .collect::<Vec<_>>()
        .join("\n")
}

/// The excerpt transform: lossy UTF-8 cut on a scalar boundary at 4 KiB, then
/// redacted. Key files show nothing; `.env` files show keys only.
pub fn excerpt(path: &[u8], bytes: &[u8]) -> (String, bool) {
    let name = path
        .rsplit(|b| *b == b'/')
        .next()
        .unwrap_or(path)
        .to_ascii_lowercase();
    if name.ends_with(b".pem") || name.ends_with(b".key") {
        return ("<redacted>".into(), false);
    }
    let text = String::from_utf8_lossy(bytes);
    let truncated = text.len() > EXCERPT_BYTES;
    let mut cut = text.len().min(EXCERPT_BYTES);
    while !text.is_char_boundary(cut) {
        cut -= 1;
    }
    let text = &text[..cut];
    let shown = if name == b".env" || name.starts_with(b".env.") {
        env_keys(text)
    } else {
        redact(&without_pem(text))
    };
    (shown, truncated)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn excerpts_are_redacted_by_file_kind_and_cut_at_4_kib() {
        let (text, _) = excerpt(b"compose.yml", b"DATABASE_URL: postgresql://postgres:hunter2@db:5432/app\nPOSTGRES_PASSWORD: changethis\n");
        assert!(
            !text.contains("hunter2") && !text.contains("changethis"),
            "{text}"
        );
        assert!(text.contains("db:5432/app"));
        let (text, _) = excerpt(
            b"config/.env.local",
            b"# comment\nSECRET_KEY=abc\nDOMAIN=example.com\n",
        );
        assert_eq!(text, "SECRET_KEY=<redacted>\nDOMAIN=<redacted>");
        // Comments, continuation lines and multi-line values never appear.
        let (text, _) = excerpt(
            b".env",
            b"PRIVATE_KEY=\"-----BEGIN RSA PRIVATE KEY-----\nMIIEsecretKEYbody\n-----END RSA PRIVATE KEY-----\"\n# old token ghp_secret123\nexport API=1\n",
        );
        assert_eq!(text, "PRIVATE_KEY=<redacted>\nexport API=<redacted>");
        // An excerpt that starts inside a PEM block shows none of it.
        let (text, _) = excerpt(
            b"notes.md",
            b"MIIEsecretKEYbody\n-----END RSA PRIVATE KEY-----\nafter",
        );
        assert_eq!(text, "<redacted>\nafter");
        assert_eq!(excerpt(b"certs/server.KEY", b"anything").0, "<redacted>");
        let (text, _) = excerpt(
            b"notes.md",
            b"before\n-----BEGIN RSA PRIVATE KEY-----\nMIIE\n-----END RSA PRIVATE KEY-----\nafter",
        );
        assert_eq!(text, "before\n<redacted>\nafter");
        let long = "é".repeat(3000);
        let (text, truncated) = excerpt(b"a.txt", long.as_bytes());
        assert!(truncated && text.len() <= EXCERPT_BYTES && text.chars().all(|c| c == 'é'));
    }
}
