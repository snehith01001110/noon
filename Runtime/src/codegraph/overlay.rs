//! LM5a: a task's overlay, from the deltas the runtime sends (LM4). Each path
//! a delta names is read from the task's worktree as the base reads a file
//! (opened without following a link, digested the same way, `base::file_row`)
//! and compared with the base:
//! - the same digest as the base's (or gone, and not in the base): no overlay
//!   row (a revert removes the row it had);
//! - another digest: `modified`; not in the base: `added` (unless the
//!   repository's own ignore rules ignore it); in the base and gone: `deleted`.
//!
//! A delta with `relist` also asks Git which paths changed: the worktree's
//! status (as the runtime's status sampler asks it, repository programs off)
//! and what the branch committed since it left the base's commit (`git diff
//! --name-only <merge base> HEAD`), at most `MAX_LISTED` paths in path order
//! (past them the session is `tracking_limited`). The session's rows are
//! checked again too, so a file reverted or committed back to the base's
//! content goes.
//!
//! A row unchanged since the last delta isn't written, so the session's
//! revision moves only when its overlay does. Nothing here writes to the
//! worktree or its repository: reads are `O_RDONLY`, and Git only reads.

use super::base;
use super::store::{OverlayRow, OverlayStatus, SessionRow, Store};
use crate::architecture::inventory::Parents;
use anyhow::{Context, Result};
use std::collections::BTreeSet;
use std::fs::File;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

/// Paths one listing keeps at most.
pub const MAX_LISTED: usize = 10_000;
/// Git's time for a listing.
const GIT_TIME: Duration = Duration::from_secs(10);

/// One delta, as the runtime sends it.
#[derive(Debug, Clone)]
pub struct Delta {
    pub session: String,
    pub worktree: PathBuf,
    pub paths: Vec<Vec<u8>>,
    pub relist: bool,
    pub live: bool,
    pub observed_at: i64,
}

/// What a delta did to its session.
#[derive(Debug, PartialEq, Eq)]
pub struct Applied {
    pub revision: i64,
    pub changed: bool,
    /// Rows in the session's overlay now.
    pub files: usize,
    pub overlay_digest: String,
    pub tracking_limited: bool,
    /// Why Git couldn't list the worktree, when it couldn't.
    pub listing_failed: Option<String>,
}

/// A path a delta may name: relative, no empty, `.` or `..` part, nothing in
/// `.git`.
fn valid(path: &[u8]) -> bool {
    // OS and editor clutter is never part of a map (P0.7), nor of an overlay.
    !path.is_empty()
        && !crate::architecture::inventory::is_clutter(path)
        && !path.starts_with(b"/")
        && path.split(|b| *b == b'/').all(|part| {
            !part.is_empty() && part != b"." && part != b".." && !part.eq_ignore_ascii_case(b".git")
        })
}

/// The worktree's changed paths, from Git.
struct Listed {
    paths: BTreeSet<Vec<u8>>,
    limited: bool,
    head: Option<String>,
    merge_base: Option<String>,
}

/// Output one listing reads at most from each Git command; past it, the
/// complete records read are kept and the session is `tracking_limited`.
const LISTING_BYTES: usize = 4 * 1024 * 1024;

/// The file paths of a `git status --porcelain=v2 -z` listing (renames off),
/// leniently (LM5a review): an entry this overlay can't use is skipped, not
/// the listing: a folder (an untracked nested repository, `? vendor/lib/`), a
/// path no delta may name, or a record it doesn't know.
fn status_paths(raw: &[u8]) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    for record in raw.split(|b| *b == 0).filter(|r| !r.is_empty()) {
        let path = match record.first() {
            Some(b'1') => record.splitn(9, |b| *b == b' ').nth(8),
            Some(b'u') => record.splitn(11, |b| *b == b' ').nth(10),
            Some(b'?') if record.starts_with(b"? ") => Some(&record[2..]),
            _ => None,
        };
        if let Some(path) = path.filter(|p| !p.ends_with(b"/") && valid(p)) {
            out.push(path.to_vec());
        }
    }
    out
}

/// A capped Git output's complete NUL-terminated records, and whether it was cut.
fn complete(bytes: Vec<u8>, truncated: bool) -> (Vec<u8>, bool) {
    if !truncated {
        return (bytes, false);
    }
    let end = bytes.iter().rposition(|b| *b == 0).map_or(0, |i| i + 1);
    (bytes[..end].to_vec(), true)
}

fn listed(worktree: &Path, base_head: &str) -> Result<Listed> {
    let git = crate::review::GitReader::for_observation(worktree, Instant::now() + GIT_TIME)?;
    let (_, status, cut) = git.status_bytes(
        &[
            "-c",
            "status.renames=false",
            "status",
            "--porcelain=v2",
            "-z",
            "--untracked-files=all",
            "--ignore-submodules=all",
        ],
        LISTING_BYTES,
    )?;
    let (status, mut limited) = complete(status, cut);
    let mut paths: BTreeSet<Vec<u8>> = status_paths(&status).into_iter().collect();
    let head = git
        .text(&["rev-parse", "--verify", "--end-of-options", "HEAD^{commit}"])
        .ok();
    let merge_base = if base_head.is_empty() {
        None
    } else {
        git.text(&["merge-base", "--end-of-options", "HEAD", base_head])
            .ok()
    };
    if let Some(merge_base) = &merge_base {
        let (_, committed, cut) = git.status_bytes(
            &[
                "diff",
                "--no-renames",
                "--name-only",
                "-z",
                merge_base,
                "HEAD",
                "--",
            ],
            LISTING_BYTES,
        )?;
        let (committed, cut) = complete(committed, cut);
        limited |= cut;
        paths.extend(
            committed
                .split(|b| *b == 0)
                .filter(|p| !p.is_empty())
                .map(<[u8]>::to_vec),
        );
    }
    paths.retain(|p| valid(p));
    limited |= paths.len() > MAX_LISTED;
    let paths = paths.into_iter().take(MAX_LISTED).collect();
    Ok(Listed {
        paths,
        limited,
        head,
        merge_base,
    })
}

/// Of `paths` not in the base, those the repository's own rules ignore.
fn ignored(worktree: &Path, paths: &[Vec<u8>]) -> Result<BTreeSet<Vec<u8>>> {
    if paths.is_empty() {
        return Ok(BTreeSet::new());
    }
    let git = crate::review::GitReader::for_observation(worktree, Instant::now() + GIT_TIME)?;
    let mut input = Vec::new();
    for path in paths {
        input.extend_from_slice(path);
        input.push(0);
    }
    // `limit` bounds the reply's bytes: every path may come back.
    let limit = input.len() + 1;
    let (out, _) = git.check_ignore(input, limit)?;
    Ok(out
        .split(|b| *b == 0)
        .filter(|p| !p.is_empty())
        .map(<[u8]>::to_vec)
        .collect())
}

/// Applies a delta to its session's overlay in `store`.
pub fn apply(store: &mut Store, delta: &Delta, now: i64) -> Result<Applied> {
    let root = File::options()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(&delta.worktree)
        .context("open the task's worktree")?;
    let previous = store.session(&delta.session)?;
    // Only whether it runs, for a task with no overlay: nothing to keep.
    if previous.is_none() && !delta.relist && delta.paths.is_empty() {
        return Ok(Applied {
            revision: 0,
            changed: false,
            files: 0,
            overlay_digest: super::ids::overlay_digest([]),
            tracking_limited: false,
            listing_failed: None,
        });
    }
    let flipped = previous.as_ref().is_some_and(|s| s.row.live != delta.live);
    let base_head = store.meta()?.map(|m| m.base.head).unwrap_or_default();
    let mut paths: BTreeSet<Vec<u8>> = delta.paths.iter().filter(|p| valid(p)).cloned().collect();
    let mut row = SessionRow {
        session: delta.session.clone(),
        worktree: delta.worktree.as_os_str().as_bytes().to_vec(),
        head: previous.as_ref().and_then(|s| s.row.head.clone()),
        merge_base: previous.as_ref().and_then(|s| s.row.merge_base.clone()),
        live: delta.live,
        listed_at: previous.as_ref().and_then(|s| s.row.listed_at),
        tracking_limited: previous.as_ref().is_some_and(|s| s.row.tracking_limited),
    };
    let mut listing_failed = None;
    if delta.relist {
        // What the overlay holds is checked again: reverted or committed back.
        paths.extend(store.overlay_paths(&delta.session)?);
        match listed(&delta.worktree, &base_head) {
            Ok(Listed {
                paths: listed,
                limited,
                head,
                merge_base,
            }) => {
                paths.extend(listed);
                row.head = head;
                row.merge_base = merge_base;
                row.listed_at = Some(now);
                row.tracking_limited = limited;
            }
            // The named paths and the rows still count (LM5a review); what Git
            // would have listed is missing, so the overlay is limited.
            Err(error) => {
                row.tracking_limited = true;
                listing_failed = Some(format!("{error:#}"));
            }
        }
    }
    store.put_session(&row)?;

    // Read each path as the base reads it, before writing anything.
    let started = SystemTime::now();
    let mut parents = Parents::new(&root);
    let mut seen = Vec::with_capacity(paths.len());
    for path in &paths {
        seen.push((
            path.clone(),
            base::file_row(&mut parents, path, None, started)?,
        ));
    }
    let added: Vec<Vec<u8>> = {
        let known = store.base_digests(seen.iter().map(|(p, _)| p.as_slice()))?;
        let candidates: Vec<Vec<u8>> = seen
            .iter()
            .filter(|(p, file)| file.is_some() && !known.contains_key(p))
            .map(|(p, _)| p.clone())
            .collect();
        candidates
    };
    let ignored = ignored(&delta.worktree, &added)?;

    let mut batch = store.overlay_batch(&delta.session)?;
    for (path, file) in seen {
        let base_digest = batch.base_digest(&path)?;
        let wanted = match (file, base_digest) {
            (None, None) => None,
            (Some(_), None) if ignored.contains(&path) => None,
            (Some(file), base) if base.as_deref() == Some(file.digest.as_str()) => {
                let _ = file;
                None
            }
            (Some(file), base) => Some(OverlayRow {
                path: path.clone(),
                status: if base.is_some() {
                    OverlayStatus::Modified
                } else {
                    OverlayStatus::Added
                },
                base_digest: base,
                digest: Some(file.digest),
                size: Some(file.size),
                language: file.language,
                observed_at: delta.observed_at,
                extracted_at: Some(now),
                stale: false,
            }),
            (None, Some(base)) => Some(OverlayRow {
                path: path.clone(),
                status: OverlayStatus::Deleted,
                base_digest: Some(base),
                digest: None,
                size: None,
                language: None,
                observed_at: delta.observed_at,
                extracted_at: Some(now),
                stale: false,
            }),
        };
        match wanted {
            None => batch.remove(&path)?,
            Some(row) => {
                // Unchanged since the last delta: nothing is written.
                let same = batch
                    .existing(&path)?
                    .is_some_and(|(status, digest, base)| {
                        status == row.status && digest == row.digest && base == row.base_digest
                    });
                if !same {
                    batch.put(&row, &[])?;
                }
            }
        }
    }
    // Its rows, or whether it runs: either is news for `project.map.live`.
    let changed = batch.changed() || flipped;
    let (revision, overlay_digest) = batch.commit()?;
    Ok(Applied {
        revision,
        changed,
        files: store.overlay_paths(&delta.session)?.len(),
        overlay_digest,
        tracking_limited: row.tracking_limited,
        listing_failed,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::codegraph::store::{BaseMeta, FileRow, FileStatus, Status};
    use sha2::{Digest, Sha256};
    use std::fs;
    use std::process::Command;

    fn git(dir: &Path, args: &[&str]) -> String {
        let out = Command::new("git")
            .args([
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@t",
                "-c",
                "commit.gpgsign=false",
            ])
            .args(args)
            .current_dir(dir)
            .env_remove("GIT_DIR")
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8(out.stdout).unwrap().trim().to_owned()
    }

    fn digest(bytes: &[u8]) -> String {
        format!("sha256:{:x}", Sha256::digest(bytes))
    }

    /// A repository with `files` committed, and a store whose base holds them.
    fn based(files: &[(&str, &str)]) -> (tempfile::TempDir, PathBuf, Store) {
        let temp = tempfile::tempdir().unwrap();
        let repo = temp.path().join("repo");
        fs::create_dir(&repo).unwrap();
        git(&repo, &["init", "-q", "-b", "main"]);
        for (path, content) in files {
            let path = repo.join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, content).unwrap();
        }
        git(&repo, &["add", "-A"]);
        git(&repo, &["commit", "-qm", "base"]);
        let head = git(&repo, &["rev-parse", "HEAD"]);
        let project = temp.path().join("project");
        fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        store
            .begin_base(
                &BaseMeta {
                    extractor: "test".into(),
                    generation: 1,
                    head,
                    index_sha256: String::new(),
                    publication_id: "sha256:p".into(),
                },
                "sha256:listing",
            )
            .unwrap();
        let mut batch = store.base_batch().unwrap();
        let mut sorted = files.to_vec();
        sorted.sort();
        for (path, content) in sorted {
            batch
                .put_file(
                    &FileRow {
                        path: path.as_bytes().to_vec(),
                        owner: None,
                        language: None,
                        size: content.len() as i64,
                        lines: None,
                        digest: digest(content.as_bytes()),
                        flags: 0,
                        status: FileStatus::Extracted,
                        stamp: None,
                    },
                    &[],
                )
                .unwrap();
        }
        batch.commit().unwrap();
        store.finish_base(Status::Complete, &[]).unwrap();
        (temp, repo, store)
    }

    fn delta(repo: &Path, paths: &[&str], relist: bool) -> Delta {
        Delta {
            session: "s".into(),
            worktree: repo.to_path_buf(),
            paths: paths.iter().map(|p| p.as_bytes().to_vec()).collect(),
            relist,
            live: true,
            observed_at: 7,
        }
    }

    fn overlay(store: &Store) -> Vec<(String, &'static str)> {
        store
            .overlay_files("s", 100)
            .unwrap()
            .into_iter()
            .map(|(p, s)| (String::from_utf8(p).unwrap(), s.as_str()))
            .collect()
    }

    #[test]
    fn changes_against_the_base_become_rows_and_reverts_remove_them() {
        let (_temp, repo, mut store) = based(&[
            ("src/a.js", "a\n"),
            ("src/b.js", "b\n"),
            (".gitignore", "build/\n"),
        ]);
        let index = fs::read(repo.join(".git/index")).unwrap();
        let head = git(&repo, &["rev-parse", "HEAD"]);

        // A modification.
        fs::write(repo.join("src/a.js"), "a changed\n").unwrap();
        let first = apply(&mut store, &delta(&repo, &["src/a.js"], false), 10).unwrap();
        assert!(first.changed && first.files == 1);
        assert_eq!(overlay(&store), [("src/a.js".into(), "modified")]);
        // The same delta again changes nothing: the revision stays.
        let again = apply(&mut store, &delta(&repo, &["src/a.js"], false), 11).unwrap();
        assert!(
            !again.changed
                && again.revision == first.revision
                && again.overlay_digest == first.overlay_digest
        );

        // Added, ignored, deleted, a link, and paths no delta may name.
        fs::write(repo.join("src/c.js"), "c\n").unwrap();
        fs::create_dir(repo.join("build")).unwrap();
        fs::write(repo.join("build/out.js"), "out\n").unwrap();
        fs::remove_file(repo.join("src/b.js")).unwrap();
        std::os::unix::fs::symlink("a.js", repo.join("src/link.js")).unwrap();
        let paths = [
            "src/c.js",
            "build/out.js",
            "src/b.js",
            "src/link.js",
            "../outside",
            ".git/config",
            "src/./x",
        ];
        apply(&mut store, &delta(&repo, &paths, false), 12).unwrap();
        assert_eq!(
            overlay(&store),
            [
                ("src/a.js".into(), "modified"),
                ("src/b.js".into(), "deleted"),
                ("src/c.js".into(), "added"),
                ("src/link.js".into(), "added")
            ]
        );

        // A revert, and a delete undone: their rows go.
        fs::write(repo.join("src/a.js"), "a\n").unwrap();
        fs::write(repo.join("src/b.js"), "b\n").unwrap();
        let reverted = apply(
            &mut store,
            &delta(&repo, &["src/a.js", "src/b.js"], false),
            13,
        )
        .unwrap();
        assert!(reverted.changed && reverted.revision > first.revision);
        assert_eq!(
            overlay(&store),
            [
                ("src/c.js".into(), "added"),
                ("src/link.js".into(), "added")
            ]
        );

        // Read only: the index and HEAD are as they were.
        assert_eq!(fs::read(repo.join(".git/index")).unwrap(), index);
        assert_eq!(git(&repo, &["rev-parse", "HEAD"]), head);
    }

    #[test]
    fn a_relist_finds_uncommitted_and_committed_changes_and_drops_what_went_back() {
        let (_temp, repo, mut store) = based(&[("a.js", "a\n"), ("b.js", "b\n"), ("c.js", "c\n")]);
        // A branch commits a change; the worktree changes another; nothing is named.
        git(&repo, &["checkout", "-qb", "task"]);
        fs::write(repo.join("b.js"), "b committed\n").unwrap();
        git(&repo, &["commit", "-qam", "task"]);
        fs::write(repo.join("c.js"), "c uncommitted\n").unwrap();
        fs::write(repo.join("new.js"), "new\n").unwrap();
        let listed = apply(&mut store, &delta(&repo, &[], true), 20).unwrap();
        assert!(listed.changed && !listed.tracking_limited);
        assert_eq!(
            overlay(&store),
            [
                ("b.js".into(), "modified"),
                ("c.js".into(), "modified"),
                ("new.js".into(), "added")
            ]
        );
        let session = store.session("s").unwrap().unwrap();
        assert!(session.row.merge_base.is_some() && session.row.listed_at == Some(20));
        // Committed back to the base's content: a relist drops it, since its rows
        // are checked again.
        fs::write(repo.join("b.js"), "b\n").unwrap();
        git(&repo, &["commit", "-qam", "back"]);
        fs::remove_file(repo.join("new.js")).unwrap();
        apply(&mut store, &delta(&repo, &[], true), 21).unwrap();
        assert_eq!(overlay(&store), [("c.js".into(), "modified")]);
        // Dropped: nothing left of it.
        store.drop_session("s").unwrap();
        assert!(store.session("s").unwrap().is_none() && overlay(&store).is_empty());
    }

    #[test]
    fn whether_a_task_runs_is_kept_and_a_task_without_changes_gets_no_row() {
        let (_temp, repo, mut store) = based(&[("a.js", "a\n")]);
        let mut ended = delta(&repo, &[], false);
        ended.live = false;
        let nothing = apply(&mut store, &ended, 1).unwrap();
        assert!(
            !nothing.changed && store.session("s").unwrap().is_none(),
            "no row for a task without changes"
        );
        fs::write(repo.join("a.js"), "changed\n").unwrap();
        apply(&mut store, &delta(&repo, &["a.js"], false), 2).unwrap();
        let told = apply(&mut store, &ended, 3).unwrap();
        assert!(
            told.changed && !store.session("s").unwrap().unwrap().row.live,
            "an ended task's overlay is kept, not live"
        );
        assert_eq!(overlay(&store), [("a.js".into(), "modified")]);
        assert!(!apply(&mut store, &ended, 4).unwrap().changed, "told once");
    }

    #[test]
    fn listings_are_read_leniently_and_capped_by_whole_records() {
        let raw = b"1 .M N... 100644 100644 100644 a b src/a.js\0? vendor/lib/\0? src/new.js\0u UU N... 1 2 3 4 a b c src/conflict.js\0# branch.oid x\0? ../outside\0? src/.DS_Store\0";
        assert_eq!(
            status_paths(raw),
            [
                b"src/a.js".to_vec(),
                b"src/new.js".to_vec(),
                b"src/conflict.js".to_vec()
            ],
            "a nested repository, a header, a path no delta may name and clutter are skipped"
        );
        assert_eq!(
            complete(b"a\0b\0c".to_vec(), true),
            (b"a\0b\0".to_vec(), true)
        );
        assert_eq!(complete(b"a\0b".to_vec(), false), (b"a\0b".to_vec(), false));
        assert_eq!(complete(b"abc".to_vec(), true), (Vec::new(), true));
    }

    #[test]
    fn a_nested_repository_and_clutter_dont_stop_or_join_a_relist() {
        let (_temp, repo, mut store) = based(&[("a.js", "a\n")]);
        fs::write(repo.join("a.js"), "changed\n").unwrap();
        let nested = repo.join("vendor/lib");
        fs::create_dir_all(&nested).unwrap();
        git(&nested, &["init", "-q"]);
        fs::write(repo.join(".DS_Store"), "finder").unwrap();
        fs::write(repo.join("a.js~"), "backup").unwrap();
        let applied = apply(&mut store, &delta(&repo, &["a.js~"], true), 1).unwrap();
        assert!(applied.listing_failed.is_none() && !applied.tracking_limited);
        assert_eq!(overlay(&store), [("a.js".into(), "modified")]);
    }

    #[test]
    fn a_listing_that_fails_still_applies_the_named_paths() {
        let (temp, _repo, mut store) = based(&[("a.js", "a\n")]);
        // A folder that is no repository: Git can't list it.
        let plain = temp.path().join("plain");
        fs::create_dir(&plain).unwrap();
        fs::write(plain.join("a.js"), "changed\n").unwrap();
        let applied = apply(&mut store, &delta(&plain, &["a.js"], true), 1).unwrap();
        assert!(applied.listing_failed.is_some() && applied.tracking_limited);
        assert_eq!(overlay(&store), [("a.js".into(), "modified")]);
    }

    #[test]
    fn a_worktree_that_is_gone_fails_without_writing() {
        let (temp, _repo, mut store) = based(&[("a.js", "a\n")]);
        let missing = delta(&temp.path().join("gone"), &["a.js"], true);
        assert!(apply(&mut store, &missing, 1).is_err());
        assert!(store.session("s").unwrap().is_none());
    }
}
