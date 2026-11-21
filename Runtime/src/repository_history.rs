//! The project's history in the Repository panel (GH1), read-only on the
//! inspection lane with `review::GitReader` (no hooks, filters, textconv or
//! external diff programs):
//! - `project.repository.log`: a page of commits from a fixed starting commit,
//!   so pages read one after another line up while HEAD moves;
//! - `project.repository.commit`: one commit's message, author, parents and
//!   changed files with their counts;
//! - `project.repository.commit_diff`: one changed file's patch, as
//!   `session.diff` returns a task's (with `highlight`, its syntax spans).
//!
//! A merge is shown against its first parent and a root commit against the
//! empty tree, as GitHub shows them; renames are detected.
use crate::git_panel::{text, NAME_LIMIT, REFS_PER_COMMIT, SUBJECT_LIMIT};
use crate::review::{self, GitReader};
use anyhow::{bail, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::{
    ffi::OsStr,
    os::unix::ffi::OsStrExt,
    path::Path,
    time::{Duration, Instant},
};

pub const CAPABILITY: &str = "repository_history_v1";
/// Most commits one page holds.
pub const PAGE_LIMIT: usize = 200;
/// Changed files listed for one commit; the rest are only counted.
const FILES: usize = 3_000;
/// One file's patch, as `session.diff` keeps a task's.
const PATCH_LIMIT: usize = 256 * 1024;
/// A commit's message body.
const BODY_LIMIT: usize = 64 * 1024;
/// The files a commit's reply lists, in bytes: far under the app's 8 MiB line (a
/// longer line ends the connection), however long the paths; the rest are counted.
const FILES_BUDGET: usize = 2 * 1024 * 1024;
const PATH_LIMIT: usize = 4096;
/// How long one listing may take.
const READ_SECONDS: u64 = 8;
/// The diff options every listing and patch shares, so their files line up.
/// (`--no-commit-id`: a root commit alone would print its ID first.)
const DIFF: [&str; 6] = [
    "-r",
    "-M",
    "--no-commit-id",
    "--no-color",
    "--no-ext-diff",
    "--no-textconv",
];

fn reader(root: &Path, common: &Path) -> Result<GitReader> {
    let reader = GitReader::until(root, Instant::now() + Duration::from_secs(14))?;
    review::verify_identity(&reader, common)
        .context("The project's folder is no longer the repository Noon added")?;
    Ok(reader)
}

/// A full object ID (SHA-1 or SHA-256), lower-case hex.
fn object_id(value: &str) -> Result<&str> {
    if !matches!(value.len(), 40 | 64)
        || !value
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    {
        bail!("Not a commit ID");
    }
    Ok(value)
}

/// `value` as a commit of this repository, or an error saying it's gone.
fn commit_named(reader: &GitReader, value: &str) -> Result<String> {
    let id = object_id(value)?;
    let (missing, out, _) = reader.status_bytes(
        &[
            "rev-parse",
            "--verify",
            "--quiet",
            &format!("{id}^{{commit}}"),
        ],
        256,
    )?;
    if missing || out.is_empty() {
        bail!("That commit is no longer in this repository");
    }
    Ok(text(out.trim_ascii(), 64))
}

/// Up to `count` commits of `rev`'s history after the first `skip`, newest
/// first, and whether more follow.
pub fn commits(
    reader: &GitReader,
    rev: &str,
    skip: usize,
    count: usize,
) -> Result<(Vec<Value>, bool)> {
    let max = format!("--max-count={}", count + 1);
    let skip = format!("--skip={skip}");
    let mut fields: Vec<Vec<u8>> = vec![];
    let mut commits = vec![];
    let mut more = false;
    reader.records(
        &[
            "log",
            "-z",
            &max,
            &skip,
            "--no-show-signature",
            "--no-color",
            "--format=%H%x00%h%x00%s%x00%an%x00%at%x00%P%x00%D",
            rev,
            "--",
        ],
        None,
        4 * 1024 * 1024,
        READ_SECONDS,
        &mut |record| {
            fields.push(record.to_vec());
            if fields.len() < 7 {
                return true;
            }
            let f = std::mem::take(&mut fields);
            if commits.len() == count {
                more = true;
                return false;
            }
            commits.push(json!({
                "sha": text(&f[0], 64),
                "short": text(&f[1], 64),
                "subject": text(&f[2], SUBJECT_LIMIT),
                "author": text(&f[3], NAME_LIMIT),
                "time": String::from_utf8_lossy(&f[4]).parse::<i64>().unwrap_or(0),
                "parents": parents(&f[5]),
                "refs": refs(&f[6]),
            }));
            true
        },
    )?;
    Ok((commits, more))
}

fn parents(raw: &[u8]) -> Vec<String> {
    raw.split(|b| *b == b' ')
        .filter(|p| !p.is_empty())
        .take(8)
        .map(|p| text(p, 64))
        .collect()
}

fn refs(raw: &[u8]) -> Vec<String> {
    raw.split(|b| *b == b',')
        .map(|r| text(r.trim_ascii(), NAME_LIMIT))
        .filter(|r| !r.is_empty())
        .take(REFS_PER_COMMIT)
        .collect()
}

/// `project.repository.log {id, from?, skip?, limit?, count?}`: `limit` commits
/// (at most `PAGE_LIMIT`) of `from`'s history (HEAD's when absent) after the
/// first `skip`; `from` names where the pages start, `more` whether others
/// follow, and with `count` `total` how many there are.
pub fn log(
    root: &Path,
    common: &Path,
    from: Option<&str>,
    skip: usize,
    limit: usize,
    count: bool,
) -> Result<Value> {
    if limit > PAGE_LIMIT {
        bail!("A page holds at most {PAGE_LIMIT} commits");
    }
    let reader = reader(root, common)?;
    let from = match from {
        Some(value) => commit_named(&reader, value)?,
        None => {
            let (missing, out, _) =
                reader.status_bytes(&["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], 256)?;
            if missing || out.is_empty() {
                return Ok(
                    json!({"from": null, "commits": [], "more": false, "total": count.then_some(0)}),
                );
            }
            text(out.trim_ascii(), 64)
        }
    };
    let (commits, more) = commits(&reader, &from, skip, limit)?;
    let total = if count {
        let out = reader.bytes(&["rev-list", "--count", &from, "--"])?;
        Some(
            String::from_utf8_lossy(out.trim_ascii())
                .parse::<u64>()
                .unwrap_or(0),
        )
    } else {
        None
    };
    Ok(json!({"from": from, "commits": commits, "more": more, "total": total}))
}

/// One changed file of a commit, as `diff-tree --raw` lists it.
struct Entry {
    status: u8,
    path: Vec<u8>,
    old: Option<Vec<u8>>,
}

/// The arguments that compare `sha` with what it's shown against.
fn compared<'a>(sha: &'a str, parent: Option<&'a str>) -> Vec<&'a str> {
    match parent {
        Some(parent) => vec![parent, sha],
        None => vec!["--root", sha],
    }
}

/// The changed files (up to `limit`), streamed.
fn entries(
    reader: &GitReader,
    sha: &str,
    parent: Option<&str>,
    limit: usize,
) -> Result<(Vec<Entry>, bool)> {
    let mut args = vec!["diff-tree", "-z", "--raw"];
    args.extend(DIFF);
    args.extend(compared(sha, parent));
    let mut entries: Vec<Entry> = vec![];
    let mut status = None::<u8>;
    let mut first = None::<Vec<u8>>;
    let mut more = false;
    reader.records(&args, None, PATH_LIMIT * 2, READ_SECONDS, &mut |record| {
        let Some(code) = status else {
            if entries.len() == limit {
                more = true;
                return false;
            }
            // ":100644 100644 <old> <new> R085"
            status = record
                .rsplit(|b| *b == b' ')
                .next()
                .and_then(|s| s.first().copied());
            return true;
        };
        let pair = matches!(code, b'R' | b'C');
        match first.take() {
            None if pair => first = Some(record.to_vec()),
            old => {
                entries.push(Entry {
                    status: code,
                    path: record.to_vec(),
                    old,
                });
                status = None;
            }
        }
        true
    })?;
    Ok((entries, more))
}

/// Each listed file's added and removed lines (None: binary), in `entries`' order.
fn counts(
    reader: &GitReader,
    sha: &str,
    parent: Option<&str>,
    limit: usize,
) -> Result<Vec<Option<(u64, u64)>>> {
    let mut args = vec!["diff-tree", "-z", "--numstat"];
    args.extend(DIFF);
    args.extend(compared(sha, parent));
    let mut counts = vec![];
    // A rename's counts come with an empty path, then its two paths.
    let mut paths_left = 0;
    reader.records(&args, None, PATH_LIMIT * 2, READ_SECONDS, &mut |record| {
        if paths_left > 0 {
            paths_left -= 1;
            return true;
        }
        if counts.len() == limit {
            return false;
        }
        let mut fields = record.splitn(3, |b| *b == b'\t');
        let added = fields
            .next()
            .and_then(|v| std::str::from_utf8(v).ok()?.parse::<u64>().ok());
        let removed = fields
            .next()
            .and_then(|v| std::str::from_utf8(v).ok()?.parse::<u64>().ok());
        if fields.next().is_some_and(<[u8]>::is_empty) {
            paths_left = 2;
        }
        counts.push(added.zip(removed));
        true
    })?;
    Ok(counts)
}

/// " 3 files changed, 10 insertions(+), 2 deletions(-)" as (files, added, removed).
fn shortstat(reader: &GitReader, sha: &str, parent: Option<&str>) -> Result<(u64, u64, u64)> {
    let mut args = vec!["diff-tree", "--shortstat"];
    args.extend(DIFF);
    args.extend(compared(sha, parent));
    let out = reader.bytes(&args)?;
    let mut found = (0, 0, 0);
    for part in String::from_utf8_lossy(&out).split(',') {
        let mut words = part.split_whitespace();
        let (Some(number), Some(word)) = (words.next(), words.next()) else {
            continue;
        };
        let number = number.parse().unwrap_or(0);
        if word.starts_with("file") {
            found.0 = number;
        } else if word.starts_with("insertion") {
            found.1 = number;
        } else if word.starts_with("deletion") {
            found.2 = number;
        }
    }
    Ok(found)
}

/// `project.repository.commit {id, sha}`.
pub fn commit(root: &Path, common: &Path, sha: &str) -> Result<Value> {
    let reader = reader(root, common)?;
    let sha = commit_named(&reader, sha)?;
    let out = reader.bytes(&[
        "log",
        "-1",
        "-z",
        "--no-show-signature",
        "--no-color",
        "--format=%H%x00%h%x00%P%x00%an%x00%at%x00%cn%x00%ct%x00%D%x00%s%x00%b",
        &sha,
        "--",
    ])?;
    let f: Vec<&[u8]> = out.splitn(10, |b| *b == 0).collect();
    if f.len() < 10 {
        bail!("Git described the commit in an unexpected form");
    }
    let parents = parents(f[2]);
    let parent = parents.first().map(String::as_str);
    let time = |raw: &[u8]| String::from_utf8_lossy(raw).parse::<i64>().unwrap_or(0);
    let body = f[9].strip_suffix(b"\0").unwrap_or(f[9]).trim_ascii_end();
    let (entries, mut truncated) = entries(&reader, &sha, parent, FILES)?;
    let counts = counts(&reader, &sha, parent, entries.len())?;
    // Counts line up with the listing only when both list the same files.
    let counts = if counts.len() == entries.len() {
        counts
    } else {
        vec![None; entries.len()]
    };
    let (mut files, mut added, mut removed, mut size) = (vec![], 0, 0, 0);
    for (entry, count) in entries.iter().zip(&counts) {
        let file = json!({
            "id": STANDARD.encode(&entry.path),
            "path": text(&entry.path, PATH_LIMIT),
            "old_path": entry.old.as_deref().map(|old| text(old, PATH_LIMIT)),
            "status": (entry.status as char).to_string(),
            "additions": count.map(|c| c.0),
            "deletions": count.map(|c| c.1),
            "binary": count.is_none(),
        });
        size += serde_json::to_vec(&file).map_or(0, |bytes| bytes.len()) + 1;
        if size > FILES_BUDGET {
            truncated = true;
            break;
        }
        if let Some((a, r)) = count {
            added += a;
            removed += r;
        }
        files.push(file);
    }
    let changed = if truncated {
        let (files, a, r) = shortstat(&reader, &sha, parent)?;
        (added, removed) = (a, r);
        files
    } else {
        files.len() as u64
    };
    Ok(json!({
        "sha": text(f[0], 64),
        "short": text(f[1], 64),
        "parents": parents,
        "compared_to": parent,
        "author": text(f[3], NAME_LIMIT),
        "time": time(f[4]),
        "committer": text(f[5], NAME_LIMIT),
        "committed": time(f[6]),
        "refs": refs(f[7]),
        "subject": text(f[8], SUBJECT_LIMIT),
        "body": text(body, BODY_LIMIT),
        "files": files,
        "files_truncated": truncated,
        "changed": changed,
        "additions": added,
        "deletions": removed,
        "observed_at": crate::protocol::now(),
    }))
}

/// `project.repository.commit_diff {id, sha, file_id, highlight?}`: the patch of
/// one file `commit` listed (a rename with its old path), shaped like `session.diff`'s.
pub fn commit_diff(
    root: &Path,
    common: &Path,
    sha: &str,
    file_id: &str,
    highlight: bool,
) -> Result<Value> {
    let path = STANDARD
        .decode(file_id)
        .context("Not a file of this commit")?;
    let reader = reader(root, common)?;
    let sha = commit_named(&reader, sha)?;
    let raw = reader.bytes(&["log", "-1", "--format=%P", &sha, "--"])?;
    let parents = parents(raw.trim_ascii());
    let parent = parents.first().map(String::as_str);
    let (entries, _) = entries(&reader, &sha, parent, usize::MAX)?;
    let entry = entries
        .into_iter()
        .find(|e| e.path == path)
        .context("That file isn't changed in this commit")?;
    let mut args: Vec<&OsStr> = ["diff-tree", "-p"].iter().map(OsStr::new).collect();
    args.extend(DIFF.iter().map(OsStr::new));
    args.extend(compared(&sha, parent).into_iter().map(OsStr::new));
    args.push(OsStr::new("--"));
    if let Some(old) = &entry.old {
        args.push(OsStr::from_bytes(old));
    }
    args.push(OsStr::from_bytes(&entry.path));
    let (_, bytes, truncated) = reader.os_status_bytes(&args, PATCH_LIMIT)?;
    let binary = bytes.contains(&0)
        || bytes
            .split(|b| *b == b'\n')
            .any(|line| line.starts_with(b"Binary files ") || line == b"GIT binary patch");
    let mut reply = json!({
        "session_id": "",
        "file_id": file_id,
        "path": text(&entry.path, PATH_LIMIT),
        "patch": if binary { String::new() } else { String::from_utf8_lossy(&bytes).into_owned() },
        "binary": binary,
        "truncated": truncated,
        "observed_at": crate::protocol::now(),
    });
    if highlight {
        crate::patch_spans::add(&mut reply);
    }
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_full_lower_case_ids_name_a_commit() {
        assert!(object_id(&"a".repeat(40)).is_ok());
        assert!(object_id(&"0".repeat(64)).is_ok());
        for bad in [
            "HEAD",
            "",
            "abc1234",
            "-a",
            &"A".repeat(40),
            &"g".repeat(40),
            &"a".repeat(41),
        ] {
            assert!(object_id(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn parents_and_refs_are_bounded() {
        assert_eq!(parents(b"a b  c"), ["a", "b", "c"]);
        assert_eq!(
            refs(b"HEAD -> main, origin/main, tag: v1"),
            ["HEAD -> main", "origin/main", "tag: v1"]
        );
        assert_eq!(refs(&b"x,".repeat(50)).len(), REFS_PER_COMMIT);
    }
}
