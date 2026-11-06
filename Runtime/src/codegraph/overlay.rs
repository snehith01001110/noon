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
use super::live;
use super::store::{Note, OverlayRow, OverlayStatus, SessionRow, Status, Store};
use crate::architecture::inventory::Parents;
use anyhow::{Context, Result};
use std::collections::{BTreeSet, HashMap};
use std::fs::File;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::io::AsRawFd;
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
    /// Paths left as they were because they couldn't be read (a file with no
    /// read permission) or checked against the ignore rules, and the first
    /// reason (LM5a review). The overlay is then `tracking_limited`.
    pub unread: usize,
    pub unread_reason: Option<String>,
    /// LM5b: what limited the changed files' edges (a budget, an analyzer that
    /// panicked), if anything.
    pub edge_notes: Vec<Note>,
    /// SK2a: how long each phase took, for a slow delta's log line.
    pub timings: Timings,
}

/// SK2a: one delta's phases, in milliseconds: listing the worktree (a relist),
/// reading the paths, asking Git which added ones are ignored, writing the
/// rows, making the changed files' symbols, resolving their edges, and
/// committing.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Timings {
    pub list: u64,
    pub read: u64,
    pub ignore: u64,
    pub write: u64,
    pub symbols: u64,
    pub edges: u64,
    pub commit: u64,
}

impl Timings {
    pub fn json(&self) -> serde_json::Value {
        serde_json::json!({"list": self.list, "read": self.read, "ignore": self.ignore, "write": self.write,
                           "symbols": self.symbols, "edges": self.edges, "commit": self.commit})
    }
}

/// Milliseconds since the last lap.
struct Laps(Instant);

impl Laps {
    fn lap(&mut self) -> u64 {
        let now = Instant::now();
        let ms = now.duration_since(self.0).as_millis() as u64;
        self.0 = now;
        ms
    }
}

/// Whether `path` is in a nested repository (a submodule or an untracked
/// clone), or is one: a folder on its way, or the path itself, holds `.git`.
/// The map never holds their files (the inventory doesn't look inside), so an
/// overlay doesn't either; Git refuses them as pathspecs (LM5a review). Read
/// without following links, like the files. `folders` keeps each folder's
/// answer for one delta, so a folder is asked once however many paths it holds.
///
/// RB3 review: a folder on the way whose files the base holds isn't one,
/// though it holds `.git` (`git init` in a tracked folder): Git still lists
/// the changes inside it, and the map holds them (`tracked`).
fn nested(
    parents: &mut Parents<'_>,
    path: &[u8],
    folders: &mut HashMap<Vec<u8>, bool>,
    tracked: &dyn Fn(&[u8]) -> bool,
) -> bool {
    let mut end = 0;
    loop {
        let cut = path[end..]
            .iter()
            .position(|b| *b == b'/')
            .map_or(path.len(), |i| end + i);
        let leaf = cut == path.len();
        let holds = match folders.get(&path[..cut]) {
            Some(holds) => *holds,
            None => {
                let mut probe = path[..cut].to_vec();
                probe.extend_from_slice(b"/.git");
                // A folder that is gone or isn't one (a file) holds nothing.
                let holds = parents.of(&probe).is_ok_and(|(dir, name)| {
                    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
                    unsafe {
                        libc::fstatat(
                            dir.as_raw_fd(),
                            name.as_ptr(),
                            &mut stat,
                            libc::AT_SYMLINK_NOFOLLOW,
                        ) == 0
                    }
                });
                let holds = holds && (leaf || !tracked(&path[..cut]));
                if !leaf {
                    folders.insert(path[..cut].to_vec(), holds);
                }
                holds
            }
        };
        if holds {
            return true;
        }
        if leaf {
            return false;
        }
        end = cut + 1;
    }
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
    let mut laps = Laps(Instant::now());
    let mut timings = Timings::default();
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
            unread: 0,
            unread_reason: None,
            edge_notes: Vec::new(),
            timings,
        });
    }
    let flipped = previous.as_ref().is_some_and(|s| s.row.live != delta.live);
    let meta = store.meta()?;
    // LM5b: rows checked while a base is being built are stale until checked
    // against the finished one.
    let building = meta.as_ref().is_some_and(|m| m.status == Status::Building);
    let base_head = meta.map(|m| m.base.head).unwrap_or_default();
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
    timings.list = laps.lap();
    // Read each path as the base reads it, before writing anything. One path
    // that can't be used costs only itself (LM5a review): a file in a nested
    // repository is no part of the map, and one that can't be read keeps the
    // row it had, the overlay limited.
    let started = SystemTime::now();
    let mut parents = Parents::new(&root);
    let mut seen = Vec::with_capacity(paths.len());
    let mut unread = 0;
    let mut unread_reason = None;
    let mut folders = HashMap::new();
    let mut inside_nested = Vec::new();
    for path in &paths {
        let tracked = |folder: &[u8]| store.holds_under(folder).unwrap_or(true);
        if nested(&mut parents, path, &mut folders, &tracked) {
            inside_nested.push(path.clone());
            continue;
        }
        match base::file_row(&mut parents, path, None, started) {
            Ok(file) => seen.push((path.clone(), file)),
            Err(error) => {
                unread += 1;
                unread_reason.get_or_insert_with(|| format!("{error:#}"));
            }
        }
    }
    let added: BTreeSet<Vec<u8>> = {
        let known = store.base_digests(seen.iter().map(|(p, _)| p.as_slice()))?;
        seen.iter()
            .filter(|(p, file)| file.is_some() && !known.contains_key(p))
            .map(|(p, _)| p.clone())
            .collect()
    };
    let candidates: Vec<Vec<u8>> = added.iter().cloned().collect();
    timings.read = laps.lap();
    let ignored = match ignored(&delta.worktree, &candidates) {
        Ok(ignored) => ignored,
        // Whether they're ignored is unknown, so none of them is written.
        Err(error) => {
            unread += added.len();
            unread_reason.get_or_insert_with(|| format!("{error:#}"));
            seen.retain(|(p, _)| !added.contains(p));
            BTreeSet::new()
        }
    };
    row.tracking_limited |= unread > 0;
    timings.ignore = laps.lap();

    // The session's row is written with its overlay, in one transaction.
    let mut batch = store.overlay_batch_for(&row)?;
    // LMF1 review: the paths whose presence or kind in the view this delta
    // changes, which wake the web analysis.
    let mut appeared: Vec<Vec<u8>> = Vec::new();
    let mut symbolize: Vec<(Vec<u8>, Option<String>, Option<i64>)> = Vec::new();
    // RB3 (LM5a review): a row written before its folder became a nested
    // repository (`git init` in a subfolder) goes, as the folder is no part of
    // the map now; the view goes back to the base there.
    for path in inside_nested {
        if batch.existing(&path)?.is_some() {
            batch.remove(&path)?;
            appeared.push(path);
        }
    }
    for (path, file) in seen {
        let base_digest = batch.base_digest(&path)?;
        let prior = batch.existing(&path)?;
        // In the view: present, and a regular file (not a link or special file).
        let regular = |digest: Option<&str>| digest.is_some_and(|d| d != "link" && d != "other");
        let in_base = (base_digest.is_some(), regular(base_digest.as_deref()));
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
                stale: building,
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
                stale: building,
            }),
        };
        let was = match &prior {
            Some((status, digest, _, _)) => (
                *status != OverlayStatus::Deleted,
                regular(digest.as_deref()),
            ),
            None => in_base,
        };
        let now = match &wanted {
            Some(row) => (
                row.status != OverlayStatus::Deleted,
                regular(row.digest.as_deref()),
            ),
            None => in_base,
        };
        if was != now {
            appeared.push(path.clone());
        }
        match wanted {
            None => batch.remove(&path)?,
            Some(row) => {
                // LM10: a file whose symbols weren't made from this content and
                // extraction gets them again (LM10b review: a file deleted
                // outright, one that couldn't be read last time, a new version).
                if atlas_syntax::symbols::Language::of(&path).is_some() {
                    let want = super::symbols::wanted(row.digest.as_deref());
                    if !super::symbols::made_from(batch.symbol_source(&path)?.as_ref(), &want) {
                        symbolize.push((path.clone(), row.digest.clone(), row.size));
                    }
                }
                // Unchanged since the last delta: nothing is written. A stale row
                // checked again against a finished base is written (LM5b).
                let same = batch
                    .existing(&path)?
                    .is_some_and(|(status, digest, base, stale)| {
                        status == row.status
                            && digest == row.digest
                            && base == row.base_digest
                            && stale == row.stale
                    });
                if !same {
                    // LM5b review: a rewritten row keeps its edges until this
                    // delta's resolution replaces them (a panicked language,
                    // or past the cap, keeps what it had); a deleted file has none.
                    let kept = if row.status == OverlayStatus::Deleted {
                        Vec::new()
                    } else {
                        batch.edges_of(&path)?
                    };
                    batch.put(&row, &kept)?;
                }
            }
        }
    }
    timings.write = laps.lap();
    // LM10: their definitions in the worktree (none for a deleted file).
    for (path, digest, size) in symbolize {
        let found = match &digest {
            None => Some(atlas_syntax::symbols::Definitions::default()),
            Some(digest) => super::symbols::of_changed(&mut parents, &path, digest, size),
        };
        // None (unreadable, or changed again): not made, so a reader says
        // `pending` and the next delta tries again.
        if let Some(found) = found {
            batch.set_symbols(&path, digest.as_deref(), &found)?;
        }
    }
    timings.symbols = laps.lap();
    // LM5b: the edges of the session's changed files, in its view as now
    // written, whenever the view changed or the worktree was listed again.
    let mut edge_notes = Vec::new();
    if batch.changed() || delta.relist {
        let sources: Vec<(Vec<u8>, String)> = batch
            .changed_files()?
            .into_iter()
            .filter(|(path, _)| live::resolves(path))
            .collect();
        // The languages this delta's paths touch, or all on a relist (LM5c review).
        let touched: Vec<Vec<u8>> = paths.iter().cloned().collect();
        let scope = live::Scope {
            touched: &touched,
            appeared: &appeared,
            relist: delta.relist,
            building,
        };
        let resolved = live::resolve(&batch, &mut parents, &sources, scope)?;
        for (path, edges) in &resolved.edges {
            batch.set_edges(path, edges)?;
        }
        batch.set_unresolved(&resolved.unresolved)?;
        edge_notes = resolved.notes;
    }
    // Its rows, or whether it runs: either is news for `project.map.live`.
    let changed = batch.changed() || flipped;
    timings.edges = laps.lap();
    let (revision, overlay_digest) = batch.commit()?;
    timings.commit = laps.lap();
    Ok(Applied {
        revision,
        changed,
        files: store.overlay_paths(&delta.session)?.len(),
        overlay_digest,
        tracking_limited: row.tracking_limited,
        listing_failed,
        unread,
        unread_reason,
        edge_notes,
        timings,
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
    fn a_row_inside_a_folder_that_became_a_nested_repository_goes() {
        let (_temp, repo, mut store) = based(&[("a.js", "a\n")]);
        fs::create_dir_all(repo.join("vendor/lib")).unwrap();
        fs::write(repo.join("vendor/lib/x.js"), "x\n").unwrap();
        apply(&mut store, &delta(&repo, &["vendor/lib/x.js"], false), 1).unwrap();
        assert_eq!(overlay(&store), [("vendor/lib/x.js".into(), "added")]);
        git(&repo.join("vendor/lib"), &["init", "-q"]);
        // Named again, and on a relist: the row goes either way.
        let named = apply(&mut store, &delta(&repo, &["vendor/lib/x.js"], false), 2).unwrap();
        assert!(
            named.changed && overlay(&store).is_empty(),
            "{:?}",
            overlay(&store)
        );
        fs::write(repo.join("vendor/lib/y.js"), "y\n").unwrap();
        apply(&mut store, &delta(&repo, &["vendor/lib/y.js"], true), 3).unwrap();
        assert!(overlay(&store).is_empty());
    }

    #[test]
    fn a_tracked_folder_holding_a_new_git_keeps_its_changes() {
        // RB3 review: Git still lists the changes in a folder whose files it
        // tracks, `.git` there or not, and the map holds those files.
        let (_temp, repo, mut store) = based(&[("a.js", "a\n"), ("vendor/lib/x.js", "x\n")]);
        fs::write(repo.join("vendor/lib/x.js"), "changed\n").unwrap();
        fs::write(repo.join("vendor/lib/y.js"), "new\n").unwrap();
        apply(
            &mut store,
            &delta(&repo, &["vendor/lib/x.js", "vendor/lib/y.js"], false),
            1,
        )
        .unwrap();
        git(&repo.join("vendor/lib"), &["init", "-q"]);
        apply(&mut store, &delta(&repo, &["vendor/lib/x.js"], true), 2).unwrap();
        assert_eq!(
            overlay(&store),
            [
                ("vendor/lib/x.js".into(), "modified"),
                ("vendor/lib/y.js".into(), "added")
            ]
        );
    }

    #[test]
    fn the_base_s_pass_limits_what_it_can_t_read_and_a_file_deleted_outright_is_made() {
        // LM10a and LM10b reviews.
        let big = format!(
            "def big():\n    pass\n#{}\n",
            "x".repeat(atlas_syntax::symbols::MAX_BYTES)
        );
        let (_temp, repo, mut store) = based(&[
            ("a.py", "def f():\n    pass\n"),
            ("big.py", big.as_str()),
            ("gone.py", "def g():\n    pass\n"),
        ]);
        let root = fs::File::open(&repo).unwrap();
        let mut parents = crate::architecture::inventory::Parents::new(&root);
        let rows = store.file_rows().unwrap();
        let mut go = |_: &mut Store| crate::codegraph::base::Step::Continue;
        // a.py changed after its listing: not made from the wrong content.
        fs::write(repo.join("a.py"), "def other():\n    pass\n").unwrap();
        crate::codegraph::symbols::index(&mut store, &mut parents, &rows, &mut go).unwrap();
        assert_eq!(store.symbol_source(b"a.py").unwrap(), None);
        let big = store.symbol_source(b"big.py").unwrap().unwrap();
        assert_eq!(big.limited.as_deref(), Some("too_large"));
        assert!(store.symbols_of(b"big.py").unwrap().is_empty());
        let gone = store.symbol_source(b"gone.py").unwrap().unwrap();
        assert_eq!(
            (gone.limited, store.symbols_of(b"gone.py").unwrap().len()),
            (None, 1)
        );
        // A task deletes gone.py without changing it first: made (none).
        fs::remove_file(repo.join("gone.py")).unwrap();
        apply(&mut store, &delta(&repo, &["gone.py"], false), 1).unwrap();
        let source = store
            .overlay_symbol_source("s", b"gone.py")
            .unwrap()
            .unwrap();
        assert_eq!(
            (source.digest, source.version.as_str()),
            (None, atlas_syntax::symbols::VERSION)
        );
        // A stored source of another version is made again at the next delta.
        store
            .conn
            .execute("UPDATE overlay_symbol_files SET version = 'old'", [])
            .unwrap();
        apply(&mut store, &delta(&repo, &["gone.py"], false), 2).unwrap();
        let source = store
            .overlay_symbol_source("s", b"gone.py")
            .unwrap()
            .unwrap();
        assert_eq!(source.version, atlas_syntax::symbols::VERSION);
    }

    #[test]
    fn a_changed_file_gets_its_own_definitions_and_loses_them_with_its_row() {
        // LM10: from the worktree, again only when its content moves.
        let (_temp, repo, mut store) = based(&[("a.py", "def f():\n    pass\n"), ("b.txt", "b\n")]);
        let names = |store: &Store| -> Vec<String> {
            store
                .overlay_symbols_of("s", b"a.py")
                .unwrap()
                .into_iter()
                .map(|s| s.name)
                .collect()
        };
        fs::write(
            repo.join("a.py"),
            "def f():\n    pass\n\ndef g():\n    pass\n",
        )
        .unwrap();
        fs::write(repo.join("b.txt"), "changed\n").unwrap();
        apply(&mut store, &delta(&repo, &["a.py", "b.txt"], false), 1).unwrap();
        assert_eq!(names(&store), ["f", "g"]);
        assert!(
            store.overlay_symbols_of("s", b"b.txt").unwrap().is_empty(),
            "no language, no symbols"
        );
        // Deleted: none; back to the base: the row and its symbols go.
        fs::remove_file(repo.join("a.py")).unwrap();
        apply(&mut store, &delta(&repo, &["a.py"], false), 2).unwrap();
        assert!(names(&store).is_empty());
        fs::write(
            repo.join("a.py"),
            "def f():\n    pass\n\ndef g():\n    pass\n",
        )
        .unwrap();
        apply(&mut store, &delta(&repo, &["a.py"], false), 3).unwrap();
        assert_eq!(names(&store), ["f", "g"]);
        fs::write(repo.join("a.py"), "def f():\n    pass\n").unwrap();
        apply(&mut store, &delta(&repo, &["a.py"], false), 4).unwrap();
        assert!(names(&store).is_empty());
        assert_eq!(overlay(&store), [("b.txt".into(), "modified")]);
    }

    fn shape(changes: &crate::codegraph::symbols::FileChanges) -> Vec<(String, u32, &'static str)> {
        changes
            .iter()
            .map(|(s, c)| (s.name.clone(), s.line, c.as_str()))
            .collect()
    }

    fn defs(source: &str) -> Vec<atlas_syntax::symbols::Symbol> {
        atlas_syntax::symbols::definitions(
            atlas_syntax::symbols::Language::Python,
            source.as_bytes(),
        )
        .symbols
    }

    #[test]
    fn a_definition_s_qualified_name_is_within_those_enclosing_it() {
        let symbols = defs("class A:\n    def __init__(self):\n        pass\n    class In:\n        def m(self):\n            pass\n\ndef __init__():\n    pass\n");
        let names: Vec<(String, String)> = symbols
            .iter()
            .map(|s| (s.name.clone(), crate::codegraph::symbols::qualified(s)))
            .collect();
        assert_eq!(
            names,
            [
                ("A".to_owned(), "A".to_owned()),
                ("__init__".to_owned(), "A.__init__".to_owned()),
                ("In".to_owned(), "A.In".to_owned()),
                ("m".to_owned(), "A.In.m".to_owned()),
                ("__init__".to_owned(), "__init__".to_owned()),
            ]
        );
    }

    #[test]
    fn definitions_are_matched_by_their_text_first_then_by_name() {
        use crate::codegraph::symbols::diff;
        // LM10b review: a class added above others with an `__init__` adds one.
        let base = "class A:\n    def __init__(self):\n        self.a = 1\n\nclass B:\n    def __init__(self):\n        self.b = 1\n";
        let added = format!("class Z:\n    def __init__(self):\n        self.z = 1\n\n{base}");
        assert_eq!(
            shape(&diff(defs(base), defs(&added))),
            [
                ("Z".to_owned(), 1, "added"),
                ("__init__".to_owned(), 2, "added")
            ]
        );
        // The first of two `f` removed: that one, not the second modified.
        let two = "def f():\n    return 1\n\ndef f():\n    return 2\n";
        let one = "def f():\n    return 2\n";
        assert_eq!(
            shape(&diff(defs(two), defs(one))),
            [("f".to_owned(), 1, "removed")]
        );
        // CO6 review: a removal is named from its own class, not another's.
        let both = "class A:\n    def __init__(self):\n        pass\n\nclass B:\n    def __init__(self):\n        pass\n";
        let only_b = "class A:\n    pass\n\nclass B:\n    def __init__(self):\n        pass\n";
        let named =
            |changes: crate::codegraph::symbols::FileChanges| -> Vec<(String, &'static str)> {
                changes
                    .iter()
                    .map(|(s, c)| (crate::codegraph::symbols::qualified(s), c.as_str()))
                    .collect()
            };
        assert_eq!(
            named(diff(defs(both), defs(only_b))),
            [
                ("A".to_owned(), "modified"),
                ("A.__init__".to_owned(), "removed")
            ]
        );
        let edited_b =
            "class A:\n    pass\n\nclass B:\n    def __init__(self):\n        self.b = 1\n";
        assert_eq!(
            named(diff(defs(both), defs(edited_b))),
            [
                ("A".to_owned(), "modified"),
                ("B.__init__".to_owned(), "modified"),
                ("A.__init__".to_owned(), "removed")
            ]
        );
        // A changed body is modified, by the task's line; a moved one unchanged.
        let before = "def a():\n    return 1\n\ndef b():\n    return 1\n";
        let after = "def b():\n    return 1\n\ndef a():\n    return 2\n";
        assert_eq!(
            shape(&diff(defs(before), defs(after))),
            [("a".to_owned(), 4, "modified")]
        );
    }

    #[test]
    fn a_task_s_changed_definitions_are_what_differs_from_the_base_s() {
        // LM10b: the base's symbols made by its pass, then a task's own.
        let big = format!(
            "def c():\n    pass\n#{}\n",
            "x".repeat(atlas_syntax::symbols::MAX_BYTES)
        );
        let (_temp, repo, mut store) = based(&[
            (
                "a.py",
                "def f():\n    return 1\n\ndef g():\n    pass\n\ndef h():\n    pass\n",
            ),
            ("c.py", "def c():\n    pass\n"),
            ("gone.py", "def x():\n    pass\n\ndef y():\n    pass\n"),
        ]);
        let root = fs::File::open(&repo).unwrap();
        let mut parents = crate::architecture::inventory::Parents::new(&root);
        let rows = store.file_rows().unwrap();
        let mut go = |_: &mut Store| crate::codegraph::base::Step::Continue;
        crate::codegraph::symbols::index(&mut store, &mut parents, &rows, &mut go).unwrap();
        // F modified, G removed, K added, H as it was; a new file; a file the
        // task made too large (limited, not "all removed"); one deleted outright.
        fs::write(
            repo.join("a.py"),
            "def f():\n    return 2\n\ndef h():\n    pass\n\ndef k():\n    pass\n",
        )
        .unwrap();
        fs::write(repo.join("b.py"), "class B:\n    pass\n").unwrap();
        fs::write(repo.join("c.py"), &big).unwrap();
        fs::remove_file(repo.join("gone.py")).unwrap();
        apply(
            &mut store,
            &delta(&repo, &["a.py", "b.py", "c.py", "gone.py"], false),
            1,
        )
        .unwrap();
        let changes = crate::codegraph::symbols::changes(&store, "s", 100).unwrap();
        type Shape = Vec<(String, u32, &'static str)>;
        let files: Vec<(String, Shape)> = changes
            .files
            .iter()
            .map(|(path, list)| (String::from_utf8_lossy(path).into_owned(), shape(list)))
            .collect();
        assert_eq!(
            files,
            [
                (
                    "a.py".to_owned(),
                    vec![
                        ("f".to_owned(), 1, "modified"),
                        ("k".to_owned(), 7, "added"),
                        ("g".to_owned(), 4, "removed")
                    ]
                ),
                ("b.py".to_owned(), vec![("B".to_owned(), 1, "added")]),
                (
                    "gone.py".to_owned(),
                    vec![
                        ("x".to_owned(), 1, "removed"),
                        ("y".to_owned(), 4, "removed")
                    ]
                ),
            ]
        );
        assert_eq!(
            changes.limited,
            [(b"c.py".to_vec(), "too_large".to_owned())]
        );
        assert!(changes.pending.is_empty(), "{:?}", changes.pending);
        assert!(!changes.truncated);
        // The cap stops the collection.
        let capped = crate::codegraph::symbols::changes(&store, "s", 2).unwrap();
        assert!(capped.truncated);
        assert_eq!(capped.files.iter().map(|f| f.1.len()).sum::<usize>(), 2);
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
    fn a_submodule_s_files_are_no_part_of_an_overlay_and_dont_stop_the_others() {
        let (temp, repo, mut store) = based(&[("a.js", "a\n")]);
        let upstream = temp.path().join("upstream");
        fs::create_dir(&upstream).unwrap();
        git(&upstream, &["init", "-q", "-b", "main"]);
        fs::write(upstream.join("lib.js"), "lib\n").unwrap();
        git(&upstream, &["add", "-A"]);
        git(&upstream, &["commit", "-qm", "lib"]);
        let url = upstream.to_str().unwrap();
        git(
            &repo,
            &[
                "-c",
                "protocol.file.allow=always",
                "submodule",
                "--quiet",
                "add",
                url,
                "sub",
            ],
        );
        git(&repo, &["commit", "-qm", "sub"]);
        fs::write(repo.join("a.js"), "changed\n").unwrap();
        fs::write(repo.join("b.js"), "added\n").unwrap();
        // Git refuses `sub/new.js` as a pathspec; it used to fail the delta.
        fs::write(repo.join("sub/new.js"), "new\n").unwrap();
        let named = delta(
            &repo,
            &["a.js", "b.js", "sub/new.js", "sub/lib.js", "sub"],
            false,
        );
        let applied = apply(&mut store, &named, 1).unwrap();
        assert!(!applied.tracking_limited && applied.unread == 0);
        assert_eq!(
            overlay(&store),
            [("a.js".into(), "modified"), ("b.js".into(), "added")]
        );
        // A relist: the committed `.gitmodules` counts, the gitlink doesn't.
        let applied = apply(&mut store, &delta(&repo, &[], true), 2).unwrap();
        assert!(applied.listing_failed.is_none() && !applied.tracking_limited);
        assert_eq!(
            overlay(&store),
            [
                (".gitmodules".into(), "added"),
                ("a.js".into(), "modified"),
                ("b.js".into(), "added")
            ]
        );
    }

    #[test]
    fn a_file_that_cant_be_read_keeps_its_row_and_limits_the_overlay() {
        use std::os::unix::fs::PermissionsExt;
        let (_temp, repo, mut store) = based(&[("a.js", "a\n"), ("c.js", "c\n")]);
        let mode = |path: &str, bits: u32| {
            fs::set_permissions(repo.join(path), fs::Permissions::from_mode(bits)).unwrap()
        };
        fs::write(repo.join("c.js"), "changed\n").unwrap();
        apply(&mut store, &delta(&repo, &["c.js"], false), 1).unwrap();
        let before = store.session("s").unwrap().unwrap();
        fs::write(repo.join("a.js"), "changed\n").unwrap();
        fs::write(repo.join("locked.js"), "secret\n").unwrap();
        mode("locked.js", 0o000);
        mode("c.js", 0o000);
        let named = delta(&repo, &["a.js", "locked.js", "c.js"], false);
        let applied = apply(&mut store, &named, 2).unwrap();
        assert_eq!(applied.unread, 2);
        assert!(applied.tracking_limited && applied.unread_reason.is_some());
        // The readable file counts; the unreadable one keeps its row.
        assert_eq!(
            overlay(&store),
            [("a.js".into(), "modified"), ("c.js".into(), "modified")]
        );
        let after = store.session("s").unwrap().unwrap();
        assert!(after.row.tracking_limited && after.revision == before.revision + 1);
        // A relist lists the unreadable file, and the rest still count.
        mode("c.js", 0o644);
        let applied = apply(&mut store, &delta(&repo, &[], true), 3).unwrap();
        assert!(applied.listing_failed.is_none());
        assert!(applied.unread == 1 && applied.tracking_limited);
        // Readable again: read, and the overlay is no longer limited.
        mode("locked.js", 0o644);
        let applied = apply(&mut store, &delta(&repo, &[], true), 4).unwrap();
        assert!(applied.unread == 0 && !applied.tracking_limited);
        assert_eq!(
            overlay(&store),
            [
                ("a.js".into(), "modified"),
                ("c.js".into(), "modified"),
                ("locked.js".into(), "added")
            ]
        );
    }

    #[test]
    fn a_worktree_that_is_gone_fails_without_writing() {
        let (temp, _repo, mut store) = based(&[("a.js", "a\n")]);
        let missing = delta(&temp.path().join("gone"), &["a.js"], true);
        assert!(apply(&mut store, &missing, 1).is_err());
        assert!(store.session("s").unwrap().is_none());
    }

    // LM5b: the edges of changed files.

    use crate::codegraph::base::Step;
    use crate::codegraph::extract;
    use crate::codegraph::live;
    use crate::codegraph::store::{Edge, Target};

    /// The base's edges and parse cache, extracted as a build does.
    fn extract_base(store: &mut Store, repo: &Path) {
        let root = File::open(repo).unwrap();
        let mut parents = Parents::new(&root);
        let rows = store.file_rows().unwrap();
        let extraction = extract::extract(store, &mut parents, &rows, &mut |_: &mut Store| {
            Step::Continue
        })
        .unwrap()
        .unwrap();
        let mut batch = store.base_batch().unwrap();
        for (path, edges) in &extraction.edges {
            batch.set_edges(path, edges).unwrap();
        }
        batch.commit().unwrap();
    }

    /// A base with edges and a parse cache, as a build leaves it.
    fn extracted(files: &[(&str, &str)]) -> (tempfile::TempDir, PathBuf, Store) {
        let (temp, repo, mut store) = based(files);
        extract_base(&mut store, &repo);
        (temp, repo, store)
    }

    fn edges(store: &mut Store, path: &str) -> Vec<Edge> {
        store
            .overlay_batch("s")
            .unwrap()
            .edges_of(path.as_bytes())
            .unwrap()
    }

    /// What an edge reaches: a path, or `?` and what didn't resolve.
    fn targets(edges: &[Edge]) -> Vec<String> {
        edges
            .iter()
            .map(|e| match &e.target {
                Target::Path(path) => String::from_utf8_lossy(path).into_owned(),
                Target::Unresolved(specifier) => format!("?{specifier}"),
            })
            .collect()
    }

    const PROJECT: &[(&str, &str)] = &[
        ("web/package.json", "{\"name\": \"web\"}\n"),
        (
            "web/tsconfig.json",
            "{\"compilerOptions\": {\"moduleResolution\": \"bundler\"}}\n",
        ),
        ("web/src/a.ts", "import { b } from './b';\n"),
        ("web/src/b.ts", "export const b = 1;\n"),
        ("web/src/c.ts", "export const c = 1;\n"),
        ("py/pyproject.toml", "[project]\nname = \"py\"\n"),
        ("py/pkg/__init__.py", ""),
        ("py/pkg/one.py", "from . import two\n"),
        ("py/pkg/two.py", "X = 1\n"),
    ];

    #[test]
    fn changed_files_have_the_edges_a_base_of_the_worktree_would_give_them() {
        let (_temp, repo, mut store) = extracted(PROJECT);
        fs::write(
            repo.join("web/src/a.ts"),
            "import { b } from './b';\nimport { n } from './new';\nimport x from './missing';\n",
        )
        .unwrap();
        fs::write(
            repo.join("web/src/new.ts"),
            "import { c } from './c';\nexport const n = c;\n",
        )
        .unwrap();
        fs::remove_file(repo.join("web/src/b.ts")).unwrap();
        fs::write(
            repo.join("py/pkg/one.py"),
            "from . import two\nfrom .three import y\n",
        )
        .unwrap();
        fs::write(repo.join("py/pkg/three.py"), "y = 1\n").unwrap();
        let before: Vec<_> = store.file_rows().unwrap();
        let applied = apply(&mut store, &delta(&repo, &[], true), 1).unwrap();
        assert!(applied.edge_notes.is_empty(), "{:?}", applied.edge_notes);
        assert_eq!(
            overlay(&store),
            [
                ("py/pkg/one.py".into(), "modified"),
                ("py/pkg/three.py".into(), "added"),
                ("web/src/a.ts".into(), "modified"),
                ("web/src/b.ts".into(), "deleted"),
                ("web/src/new.ts".into(), "added"),
            ]
        );
        // What the view says: the deleted `./b` no longer resolves.
        assert_eq!(
            targets(&edges(&mut store, "web/src/a.ts")),
            ["?./b", "?./missing", "web/src/new.ts"]
        );
        assert_eq!(
            targets(&edges(&mut store, "web/src/new.ts")),
            ["web/src/c.ts"]
        );
        assert!(
            targets(&edges(&mut store, "py/pkg/one.py")).contains(&"py/pkg/three.py".to_owned())
        );
        // The oracle: a base built from the worktree as it is now.
        let mut now: Vec<(String, String)> = Vec::new();
        for (path, _) in PROJECT
            .iter()
            .chain(&[("web/src/new.ts", ""), ("py/pkg/three.py", "")])
        {
            if let Ok(content) = fs::read_to_string(repo.join(path)) {
                now.push((path.to_string(), content));
            }
        }
        let now: Vec<(&str, &str)> = now.iter().map(|(p, c)| (p.as_str(), c.as_str())).collect();
        let (_oracle_temp, _oracle_repo, oracle) = extracted(&now);
        for path in [
            "web/src/a.ts",
            "web/src/new.ts",
            "py/pkg/one.py",
            "py/pkg/three.py",
        ] {
            let expected: Vec<Edge> = oracle_edges(&oracle, path);
            assert_eq!(edges(&mut store, path), expected, "{path}");
        }
        // The base's own edges and parse cache are untouched.
        assert_eq!(store.file_rows().unwrap(), before);
    }

    /// A base file's stored edges.
    fn oracle_edges(store: &Store, path: &str) -> Vec<Edge> {
        let mut stored: Vec<Edge> = Vec::new();
        let mut statement = store
            .conn
            .prepare(
                "SELECT target, specifier, kind, count, confidence, resolver, reason, line
                 FROM file_edges WHERE source = (SELECT id FROM files WHERE path = ?1)
                 ORDER BY kind, target IS NOT NULL, target, specifier",
            )
            .unwrap();
        let rows = statement
            .query_map([path.as_bytes()], |r| {
                Ok(Edge {
                    target: match (
                        r.get::<_, Option<Vec<u8>>>(0)?,
                        r.get::<_, Option<String>>(1)?,
                    ) {
                        (Some(path), _) => Target::Path(path),
                        (None, specifier) => Target::Unresolved(specifier.unwrap_or_default()),
                    },
                    kind: crate::codegraph::store::EdgeKind::parse(&r.get::<_, String>(2)?)
                        .unwrap(),
                    count: r.get(3)?,
                    confidence: crate::codegraph::store::Confidence::parse(&r.get::<_, String>(4)?)
                        .unwrap(),
                    resolver: r.get(5)?,
                    reason: r.get(6)?,
                    line: r.get(7)?,
                })
            })
            .unwrap();
        for row in rows {
            stored.push(row.unwrap());
        }
        stored
    }

    #[test]
    fn a_file_the_task_adds_resolves_its_other_changed_files_again() {
        let (_temp, repo, mut store) = extracted(&[
            ("package.json", "{}\n"),
            ("a.ts", "import { b } from './b.js';\n"),
        ]);
        fs::write(
            repo.join("a.ts"),
            "// changed\nimport { b } from './b.js';\n",
        )
        .unwrap();
        apply(&mut store, &delta(&repo, &["a.ts"], false), 1).unwrap();
        assert_eq!(targets(&edges(&mut store, "a.ts")), ["?./b.js"]);
        let revision = store.session("s").unwrap().unwrap().revision;
        // `a.ts` isn't named again; adding `b.ts` resolves it.
        fs::write(repo.join("b.ts"), "export const b = 1;\n").unwrap();
        let applied = apply(&mut store, &delta(&repo, &["b.ts"], false), 2).unwrap();
        assert!(applied.changed && applied.revision == revision + 1);
        assert_eq!(targets(&edges(&mut store, "a.ts")), ["b.ts"]);
        // Nothing changed: nothing is written.
        let again = apply(&mut store, &delta(&repo, &["b.ts"], false), 3).unwrap();
        assert!(!again.changed && again.revision == applied.revision);
    }

    #[test]
    fn rows_are_stale_from_a_changed_or_building_base_until_checked_again() {
        let (_temp, repo, mut store) = extracted(PROJECT);
        fs::write(repo.join("web/src/a.ts"), "import { c } from './c';\n").unwrap();
        apply(&mut store, &delta(&repo, &["web/src/a.ts"], false), 1).unwrap();
        assert_eq!(store.stale_rows("s").unwrap(), 0);
        // A base that changed leaves every row stale; a relist checks them.
        assert_eq!(store.mark_overlays_stale().unwrap(), 1);
        assert_eq!(store.stale_rows("s").unwrap(), 1);
        let applied = apply(&mut store, &delta(&repo, &[], true), 2).unwrap();
        assert!(applied.changed);
        assert_eq!(store.stale_rows("s").unwrap(), 0);
        assert_eq!(
            targets(&edges(&mut store, "web/src/a.ts")),
            ["web/src/c.ts"]
        );
        // Checked while a base is being built: stale until the next check.
        let meta = store.meta().unwrap().unwrap();
        store.begin_base(&meta.base, "sha256:another").unwrap();
        // (Not the base's content, which would be a revert.)
        fs::write(
            repo.join("web/src/a.ts"),
            "import { b } from './b';\n// building\n",
        )
        .unwrap();
        apply(&mut store, &delta(&repo, &["web/src/a.ts"], false), 3).unwrap();
        assert_eq!(store.stale_rows("s").unwrap(), 1);
        store.finish_base(Status::Complete, &[]).unwrap();
        apply(&mut store, &delta(&repo, &[], true), 4).unwrap();
        assert_eq!(store.stale_rows("s").unwrap(), 0);
    }

    #[test]
    fn a_panicking_analyzer_costs_only_its_language_s_edges() {
        let (_temp, repo, mut store) = extracted(PROJECT);
        fs::write(repo.join("web/src/a.ts"), "import { c } from './c';\n").unwrap();
        fs::write(repo.join("py/pkg/one.py"), "from . import two\n# changed\n").unwrap();
        extract::PANICKING.with(|p| p.set(Some(extract::Language::Python)));
        let applied = apply(&mut store, &delta(&repo, &[], true), 1);
        extract::PANICKING.with(|p| p.set(None));
        let applied = applied.unwrap();
        assert_eq!(
            applied
                .edge_notes
                .iter()
                .map(|n| n.code.as_str())
                .collect::<Vec<_>>(),
            ["analysis_panicked"]
        );
        assert_eq!(
            targets(&edges(&mut store, "web/src/a.ts")),
            ["web/src/c.ts"]
        );
        assert!(edges(&mut store, "py/pkg/one.py").is_empty());
        // The next delta, without the panic, gives Python its edges (`from .
        // import two` is the package's `__init__.py`, as a base resolves it).
        apply(&mut store, &delta(&repo, &[], true), 2).unwrap();
        assert_eq!(
            targets(&edges(&mut store, "py/pkg/one.py")),
            ["py/pkg/__init__.py"]
        );
    }

    /// LM5b: what one delta's edges cost in a 250,000-file view (run with
    /// `--ignored --nocapture`).
    #[test]
    #[ignore]
    fn live_edges_cost_at_250k_files() {
        let temp = tempfile::tempdir().unwrap();
        let repo = temp.path().join("repo");
        fs::create_dir_all(repo.join("src")).unwrap();
        fs::write(repo.join("package.json"), "{}\n").unwrap();
        fs::write(repo.join("src/a.ts"), "import { b } from './b.js';\n").unwrap();
        let project = temp.path().join("project");
        fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        store
            .begin_base(
                &BaseMeta {
                    extractor: "test".into(),
                    generation: 1,
                    head: String::new(),
                    index_sha256: String::new(),
                    publication_id: "sha256:p".into(),
                },
                "sha256:listing",
            )
            .unwrap();
        let mut paths: Vec<String> = (0..250_000)
            .map(|n| format!("src/pkg{:04}/mod{n:06}.ts", n / 100))
            .collect();
        paths.push("package.json".into());
        paths.push("src/a.ts".into());
        paths.sort();
        let mut batch = store.base_batch().unwrap();
        for path in &paths {
            batch
                .put_file(
                    &FileRow {
                        path: path.as_bytes().to_vec(),
                        owner: None,
                        language: None,
                        size: 30,
                        lines: None,
                        digest: digest(path.as_bytes()),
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
        let started = Instant::now();
        let applied = apply(&mut store, &delta(&repo, &["src/a.ts"], false), 1).unwrap();
        let first = started.elapsed();
        assert!(applied.changed);
        fs::write(
            repo.join("src/a.ts"),
            "import { b } from './b.js';\n// again\n",
        )
        .unwrap();
        let started = Instant::now();
        apply(&mut store, &delta(&repo, &["src/a.ts"], false), 2).unwrap();
        let second = started.elapsed();
        println!("one changed file in a 250,002-file view: {first:?} then {second:?}");
    }

    #[test]
    fn a_configuration_reached_through_extends_counts_whatever_its_name() {
        // LM5b review: `web/tsconfig.json` extends `./config/base.json`, whose
        // `bundler` resolution makes `./b` resolve.
        let files: &[(&str, &str)] = &[
            ("web/package.json", "{\"name\": \"web\"}\n"),
            (
                "web/tsconfig.json",
                "{\"extends\": \"./config/base.json\"}\n",
            ),
            (
                "web/config/base.json",
                "{\"compilerOptions\": {\"moduleResolution\": \"bundler\"}}\n",
            ),
            ("web/src/a.ts", "import { b } from './b';\n"),
            ("web/src/b.ts", "export const b = 1;\n"),
        ];
        let (_temp, repo, mut store) = extracted(files);
        let changed = "import { b } from './b';\n// changed\n";
        fs::write(repo.join("web/src/a.ts"), changed).unwrap();
        apply(&mut store, &delta(&repo, &["web/src/a.ts"], false), 1).unwrap();
        assert_eq!(
            targets(&edges(&mut store, "web/src/a.ts")),
            ["web/src/b.ts"]
        );
        let now: Vec<(&str, &str)> = files
            .iter()
            .map(|(p, c)| (*p, if *p == "web/src/a.ts" { changed } else { *c }))
            .collect();
        let (_oracle_temp, _oracle_repo, oracle) = extracted(&now);
        assert_eq!(
            edges(&mut store, "web/src/a.ts"),
            oracle_edges(&oracle, "web/src/a.ts")
        );
    }

    #[test]
    fn a_file_read_after_its_row_never_lends_its_parse_to_the_row_s_digest() {
        // LM5b review: the worktree holds D2 while the row (read a moment earlier)
        // says D1. The bytes read are parsed under their own digest, so a base
        // whose file holds D1 later gets D1's edges, not D2's.
        let (_temp, repo, mut store) = extracted(PROJECT);
        let d1 = "import { c } from './c';\n// lm5b-review-d1\n";
        let d2 = "import { b } from './b';\n// lm5b-review-d2\n";
        fs::write(repo.join("web/src/a.ts"), d2).unwrap();
        let base = store
            .base_digests([b"web/src/a.ts".as_slice()].into_iter())
            .unwrap();
        let row = SessionRow {
            session: "s".into(),
            worktree: repo.as_os_str().as_bytes().to_vec(),
            head: None,
            merge_base: None,
            live: true,
            listed_at: None,
            tracking_limited: false,
        };
        {
            let mut batch = store.overlay_batch_for(&row).unwrap();
            batch
                .put(
                    &OverlayRow {
                        path: b"web/src/a.ts".to_vec(),
                        base_digest: base.get(b"web/src/a.ts".as_slice()).cloned(),
                        digest: Some(digest(d1.as_bytes())),
                        status: OverlayStatus::Modified,
                        size: Some(d1.len() as i64),
                        language: None,
                        observed_at: 1,
                        extracted_at: Some(1),
                        stale: false,
                    },
                    &[],
                )
                .unwrap();
            let root = File::open(&repo).unwrap();
            let mut parents = Parents::new(&root);
            let touched = [b"web/src/a.ts".to_vec()];
            live::resolve(
                &batch,
                &mut parents,
                &[(b"web/src/a.ts".to_vec(), digest(d1.as_bytes()))],
                live::Scope {
                    touched: &touched,
                    appeared: &[],
                    relist: false,
                    building: false,
                },
            )
            .unwrap();
        }
        let now: Vec<(&str, &str)> = PROJECT
            .iter()
            .map(|(p, c)| (*p, if *p == "web/src/a.ts" { d1 } else { *c }))
            .collect();
        let (_base_temp, _base_repo, later) = extracted(&now);
        assert_eq!(
            targets(&oracle_edges(&later, "web/src/a.ts")),
            ["web/src/c.ts"]
        );
    }

    #[test]
    fn changed_files_whose_digest_holds_are_not_read_again() {
        // LM5b review: a delta parses only the files whose digest moved. Made
        // unreadable after the first delta, the changed files keep their edges
        // through the next one (a read would lose them).
        use std::os::unix::fs::PermissionsExt;
        let (_temp, repo, mut store) = extracted(PROJECT);
        fs::write(
            repo.join("web/src/a.ts"),
            "import { c } from './c';\n// cached\n",
        )
        .unwrap();
        fs::write(repo.join("py/pkg/one.py"), "from .two import X\n# cached\n").unwrap();
        apply(
            &mut store,
            &delta(&repo, &["web/src/a.ts", "py/pkg/one.py"], false),
            1,
        )
        .unwrap();
        let web = edges(&mut store, "web/src/a.ts");
        let python = edges(&mut store, "py/pkg/one.py");
        assert!(!web.is_empty() && !python.is_empty());
        for path in ["web/src/a.ts", "py/pkg/one.py"] {
            fs::set_permissions(repo.join(path), fs::Permissions::from_mode(0o000)).unwrap();
        }
        fs::write(repo.join("web/src/new.ts"), "export const n = 1;\n").unwrap();
        let applied = apply(&mut store, &delta(&repo, &["web/src/new.ts"], false), 2).unwrap();
        for path in ["web/src/a.ts", "py/pkg/one.py"] {
            fs::set_permissions(repo.join(path), fs::Permissions::from_mode(0o644)).unwrap();
        }
        assert!(applied.changed);
        assert_eq!(edges(&mut store, "web/src/a.ts"), web);
        assert_eq!(edges(&mut store, "py/pkg/one.py"), python);
    }

    /// LM5b review: what a delta costs a task with 1,024 changed files, once
    /// their parses are kept (run with `--ignored --nocapture`).
    #[test]
    #[ignore]
    fn many_changed_files_cost() {
        let body = "export const x = 1;\n".repeat(650);
        let files: Vec<(String, String)> = (0..1024)
            .map(|n| {
                (
                    format!("src/m{n:04}.ts"),
                    format!("import {{ x }} from './m{:04}';\n{body}", (n + 1) % 1024),
                )
            })
            .chain([("package.json".to_owned(), "{}\n".to_owned())])
            .collect();
        let refs: Vec<(&str, &str)> = files
            .iter()
            .map(|(p, c)| (p.as_str(), c.as_str()))
            .collect();
        let (_temp, repo, mut store) = extracted(&refs);
        for (path, content) in &files[..1024] {
            fs::write(repo.join(path), format!("{content}// changed\n")).unwrap();
        }
        let started = Instant::now();
        apply(&mut store, &delta(&repo, &[], true), 1).unwrap();
        let first = started.elapsed();
        fs::write(repo.join("src/new.ts"), "export const n = 1;\n").unwrap();
        let started = Instant::now();
        apply(&mut store, &delta(&repo, &["src/new.ts"], false), 2).unwrap();
        let second = started.elapsed();
        println!("1,024 changed files: the first delta {first:?}, the next {second:?}");
    }

    #[test]
    fn go_rust_and_swift_changed_files_have_the_edges_a_base_would_give_them() {
        // LM5c: a package, a module and a type the task adds, used by files it
        // changes, against a base built from the worktree.
        let files: &[(&str, &str)] = &[
            ("go/go.mod", "module example.com/app\n\ngo 1.22\n"),
            ("go/main.go", "package main\n\nimport \"example.com/app/util\"\n\nfunc main() { util.Do() }\n"),
            ("go/util/util.go", "package util\n\nfunc Do() {}\n"),
            ("go/util/more.go", "package util\n\nfunc More() {}\n"),
            ("rs/Cargo.toml", "[package]\nname = \"app\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"),
            ("rs/src/main.rs", "mod util;\nuse crate::util::helper;\n\nfn main() { helper(); }\n"),
            ("rs/src/util.rs", "pub fn helper() {}\n"),
            ("sw/Package.swift", "// swift-tools-version:5.9\nimport PackageDescription\n\nlet package = Package(name: \"App\", targets: [.executableTarget(name: \"App\")])\n"),
            ("sw/Sources/App/Model.swift", "struct Model {}\n"),
            ("sw/Sources/App/main.swift", "let model: Model = Model()\n"),
        ];
        let (_temp, repo, mut store) = extracted(files);
        let changed: &[(&str, &str)] = &[
            ("go/main.go", "package main\n\nimport (\n\t\"example.com/app/extra\"\n\t\"example.com/app/util\"\n)\n\nfunc main() { util.Do(); extra.Go() }\n"),
            ("go/extra/extra.go", "package extra\n\nfunc Go() {}\n"),
            ("rs/src/main.rs", "mod extra;\nmod util;\nuse crate::util::helper;\n\nfn main() { helper(); extra::run(); }\n"),
            ("rs/src/extra.rs", "pub fn run() {}\n"),
            ("sw/Sources/App/main.swift", "let model: Model = Model()\nlet other: Other = Other()\n"),
            ("sw/Sources/App/Other.swift", "struct Other {}\n"),
        ];
        for (path, content) in changed {
            let path = repo.join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, content).unwrap();
        }
        let applied = apply(&mut store, &delta(&repo, &[], true), 1).unwrap();
        assert!(applied.edge_notes.is_empty(), "{:?}", applied.edge_notes);
        assert_eq!(
            targets(&edges(&mut store, "go/main.go")),
            ["go/extra/extra.go", "go/util/more.go", "go/util/util.go"]
        );
        assert_eq!(
            targets(&edges(&mut store, "rs/src/main.rs")),
            ["rs/src/extra.rs", "rs/src/util.rs"]
        );
        assert_eq!(
            targets(&edges(&mut store, "sw/Sources/App/main.swift")),
            ["sw/Sources/App/Model.swift", "sw/Sources/App/Other.swift"]
        );
        let mut now: Vec<(&str, &str)> = files
            .iter()
            .filter(|(p, _)| !changed.iter().any(|(c, _)| c == p))
            .copied()
            .collect();
        now.extend_from_slice(changed);
        let (_oracle_temp, _oracle_repo, oracle) = extracted(&now);
        for (path, _) in changed {
            assert_eq!(
                edges(&mut store, path),
                oracle_edges(&oracle, path),
                "{path}"
            );
        }
    }

    /// LM5c: what a delta costs a 10,000-file Go project, whose context is
    /// every Go file (run with `--ignored --nocapture`).
    #[test]
    #[ignore]
    fn go_context_cost() {
        let mut files: Vec<(String, String)> = vec![(
            "go.mod".into(),
            "module example.com/big\n\ngo 1.22\n".into(),
        )];
        for n in 0..10_000 {
            let package = n / 50;
            let import = (package + 1) % 200;
            files.push((
                format!("p{package:03}/f{n:05}.go"),
                format!("package p{package:03}\n\nimport \"example.com/big/p{import:03}\"\n\nfunc F{n}() {{ p{import:03}.F{}() }}\n", import * 50),
            ));
        }
        let refs: Vec<(&str, &str)> = files
            .iter()
            .map(|(p, c)| (p.as_str(), c.as_str()))
            .collect();
        let (_temp, repo, mut store) = extracted(&refs);
        fs::write(
            repo.join("p000/f00000.go"),
            format!("{}// changed\n", files[1].1),
        )
        .unwrap();
        let started = Instant::now();
        apply(&mut store, &delta(&repo, &["p000/f00000.go"], false), 1).unwrap();
        let first = started.elapsed();
        fs::write(
            repo.join("p000/f00001.go"),
            format!("{}// changed\n", files[2].1),
        )
        .unwrap();
        let started = Instant::now();
        apply(&mut store, &delta(&repo, &["p000/f00001.go"], false), 2).unwrap();
        let second = started.elapsed();
        assert_eq!(edges(&mut store, "p000/f00000.go").len(), 50);
        println!("10,000 Go files: a delta {first:?}, the next {second:?}");
    }

    /// A Go project of `count` files in packages of 50, each importing the next.
    fn go_project(count: usize, tag: &str) -> Vec<(String, String)> {
        let packages = count.div_ceil(50);
        let mut files = vec![(
            "go.mod".to_owned(),
            "module example.com/big\n\ngo 1.22\n".to_owned(),
        )];
        for n in 0..count {
            let package = n / 50;
            let import = (package + 1) % packages;
            files.push((
                format!("p{package:03}/f{n:05}.go"),
                format!("package p{package:03}\n\nimport \"example.com/big/p{import:03}\"\n\n// {tag}\nfunc F{n}() {{ p{import:03}.F{}() }}\n", import * 50),
            ));
        }
        files
    }

    #[test]
    fn changed_files_past_a_deltas_sources_are_counted_until_they_fit() {
        // TR1b: 1,030 changed Python files; the first 1,024 by path resolve.
        let files: Vec<(String, String)> = (0..1030)
            .map(|n| (format!("m{n:04}.py"), "import os\n".to_owned()))
            .collect();
        let refs: Vec<(&str, &str)> = files
            .iter()
            .map(|(p, c)| (p.as_str(), c.as_str()))
            .collect();
        let (_temp, repo, mut store) = extracted(&refs);
        for (path, _) in &files {
            fs::write(repo.join(path), "import sys\n").unwrap();
        }
        let applied = apply(&mut store, &delta(&repo, &[], true), 1).unwrap();
        assert!(applied
            .edge_notes
            .iter()
            .any(|n| n.code == "overlay_edges_budget"));
        let session = store.session("s").unwrap().unwrap();
        assert_eq!(session.edges_unresolved, 6);
        // Ten of them back as they were: the rest fit, and none is counted.
        for (path, content) in files.iter().take(10) {
            fs::write(repo.join(path), content).unwrap();
        }
        let revision = session.revision;
        apply(&mut store, &delta(&repo, &[], true), 2).unwrap();
        let session = store.session("s").unwrap().unwrap();
        assert_eq!(session.edges_unresolved, 0);
        assert!(session.revision > revision, "readers read again");
    }

    #[test]
    fn files_that_leave_the_cut_for_a_language_not_woken_stay_counted_until_it_is() {
        // TR1b review: 1,020 Python files and 10 TypeScript ones; the cut falls
        // on TypeScript (by path). Ten Python files reverted in a scoped delta
        // let the TypeScript ones fit, but TypeScript isn't woken: they stay
        // counted until it is.
        let mut files: Vec<(String, String)> = (0..1020)
            .map(|n| (format!("a/m{n:04}.py"), "import os\n".to_owned()))
            .collect();
        files.extend((0..10).map(|n| {
            (
                format!("web/src/f{n}.ts"),
                "export const a = 1;\n".to_owned(),
            )
        }));
        files.push(("web/src/x.ts".into(), "export const x = 1;\n".into()));
        let refs: Vec<(&str, &str)> = files
            .iter()
            .map(|(p, c)| (p.as_str(), c.as_str()))
            .collect();
        let (_temp, repo, mut store) = extracted(&refs);
        for (path, _) in &files[..1020] {
            fs::write(repo.join(path), "import sys\n").unwrap();
        }
        for n in 0..10 {
            fs::write(
                repo.join(format!("web/src/f{n}.ts")),
                "import { x } from './x';\n",
            )
            .unwrap();
        }
        let unresolved = |store: &Store| store.session("s").unwrap().unwrap().edges_unresolved;
        apply(&mut store, &delta(&repo, &[], true), 1).unwrap();
        assert_eq!(unresolved(&store), 6);
        // Resolved (its import kept, unresolved here: no package config) or not at all.
        assert!(!edges(&mut store, "web/src/f0.ts").is_empty());
        assert!(edges(&mut store, "web/src/f9.ts").is_empty());
        let reverted: Vec<&str> = files[..10].iter().map(|(p, _)| p.as_str()).collect();
        for (path, content) in &files[..10] {
            fs::write(repo.join(path), content).unwrap();
        }
        apply(&mut store, &delta(&repo, &reverted, false), 2).unwrap();
        assert!(
            edges(&mut store, "web/src/f9.ts").is_empty(),
            "TypeScript wasn't woken"
        );
        assert_eq!(unresolved(&store), 6, "so they stay counted");
        fs::write(
            repo.join("web/src/f9.ts"),
            "import { x } from './x';\n// again\n",
        )
        .unwrap();
        apply(&mut store, &delta(&repo, &["web/src/f9.ts"], false), 3).unwrap();
        assert!(!edges(&mut store, "web/src/f9.ts").is_empty());
        assert_eq!(unresolved(&store), 0);
    }

    #[test]
    fn context_files_the_base_cache_lacks_are_parsed_once_and_at_most_512_a_delta() {
        // LM5c review: a base whose parse cache doesn't hold the Go files (an
        // older runtime's, or files that can't be cached).
        use std::os::unix::fs::PermissionsExt;
        let files = go_project(600, "lm5c-review-misses");
        let refs: Vec<(&str, &str)> = files
            .iter()
            .map(|(p, c)| (p.as_str(), c.as_str()))
            .collect();
        let (_temp, repo, mut store) = extracted(&refs);
        store.conn.execute("DELETE FROM parsed", []).unwrap();
        fs::write(
            repo.join("p000/f00000.go"),
            format!("{}// changed\n", files[1].1),
        )
        .unwrap();
        // The first delta parses 512 and waits.
        let first = apply(&mut store, &delta(&repo, &["p000/f00000.go"], false), 1).unwrap();
        assert_eq!(
            first
                .edge_notes
                .iter()
                .map(|n| n.code.as_str())
                .collect::<Vec<_>>(),
            ["overlay_edges_deferred"]
        );
        assert!(edges(&mut store, "p000/f00000.go").is_empty());
        // TR1b: the task's file whose imports wait is counted.
        let unresolved = |store: &Store| store.session("s").unwrap().unwrap().edges_unresolved;
        assert_eq!(unresolved(&store), 1);
        // The next parses the rest and resolves.
        fs::write(
            repo.join("p000/f00001.go"),
            format!("{}// changed\n", files[2].1),
        )
        .unwrap();
        let second = apply(&mut store, &delta(&repo, &["p000/f00001.go"], false), 2).unwrap();
        assert!(second.edge_notes.is_empty(), "{:?}", second.edge_notes);
        assert_eq!(edges(&mut store, "p000/f00000.go").len(), 50);
        assert_eq!(unresolved(&store), 0, "resolved now");
        // Then nothing is parsed again: context files unreadable change nothing.
        for (path, _) in &files[51..] {
            fs::set_permissions(repo.join(path), fs::Permissions::from_mode(0o000)).unwrap();
        }
        fs::write(
            repo.join("p000/f00002.go"),
            format!("{}// changed\n", files[3].1),
        )
        .unwrap();
        let third = apply(&mut store, &delta(&repo, &["p000/f00002.go"], false), 3);
        for (path, _) in &files[51..] {
            fs::set_permissions(repo.join(path), fs::Permissions::from_mode(0o644)).unwrap();
        }
        assert!(third.unwrap().edge_notes.is_empty());
        assert_eq!(edges(&mut store, "p000/f00002.go").len(), 50);
    }

    #[test]
    fn go_waits_while_a_base_is_built_and_a_delta_resolves_only_what_it_touches() {
        let files = go_project(100, "lm5c-review-scope");
        let refs: Vec<(&str, &str)> = files
            .iter()
            .map(|(p, c)| (p.as_str(), c.as_str()))
            .collect();
        let (_temp, repo, mut store) = extracted(&refs);
        fs::write(
            repo.join("p000/f00000.go"),
            format!("{}// changed\n", files[1].1),
        )
        .unwrap();
        // While a base is built: the row, stale, without edges yet.
        let meta = store.meta().unwrap().unwrap();
        store.begin_base(&meta.base, "sha256:another").unwrap();
        apply(&mut store, &delta(&repo, &["p000/f00000.go"], false), 1).unwrap();
        assert!(edges(&mut store, "p000/f00000.go").is_empty());
        assert_eq!(store.stale_rows("s").unwrap(), 1);
        // TR1b review: its imports aren't followed meanwhile, and say so.
        let unresolved = |store: &Store| store.session("s").unwrap().unwrap().edges_unresolved;
        assert_eq!(unresolved(&store), 1);
        store.finish_base(Status::Complete, &[]).unwrap();
        apply(&mut store, &delta(&repo, &[], true), 2).unwrap();
        assert_eq!(edges(&mut store, "p000/f00000.go").len(), 50);
        assert_eq!(store.stale_rows("s").unwrap(), 0);
        assert_eq!(unresolved(&store), 0);
        // A delta that touched only a README runs no analyzer (a Go panic would say).
        fs::write(repo.join("README.md"), "changed\n").unwrap();
        extract::PANICKING.with(|p| p.set(Some(extract::Language::Go)));
        let readme = apply(&mut store, &delta(&repo, &["README.md"], false), 3);
        extract::PANICKING.with(|p| p.set(None));
        let readme = readme.unwrap();
        assert!(
            readme.changed && readme.edge_notes.is_empty(),
            "{:?}",
            readme.edge_notes
        );
        assert_eq!(edges(&mut store, "p000/f00000.go").len(), 50);
    }

    #[test]
    fn a_setup_cfg_alone_wakes_python_and_its_files_resolve_as_a_base_would() {
        // LM5c review: `setup.cfg` isn't a Python file the analyzer reads, but
        // its presence withholds the package's scope.
        let (_temp, repo, mut store) = extracted(PROJECT);
        fs::write(repo.join("py/pkg/one.py"), "from . import two\n# changed\n").unwrap();
        apply(&mut store, &delta(&repo, &["py/pkg/one.py"], false), 1).unwrap();
        assert_eq!(
            targets(&edges(&mut store, "py/pkg/one.py")),
            ["py/pkg/__init__.py"]
        );
        // Only `setup.cfg` is named: Python resolves again.
        fs::write(repo.join("py/setup.cfg"), "[metadata]\nname = py\n").unwrap();
        apply(&mut store, &delta(&repo, &["py/setup.cfg"], false), 2).unwrap();
        let mut now: Vec<(&str, &str)> = PROJECT
            .iter()
            .map(|(p, c)| {
                (
                    *p,
                    if *p == "py/pkg/one.py" {
                        "from . import two\n# changed\n"
                    } else {
                        *c
                    },
                )
            })
            .collect();
        now.push(("py/setup.cfg", "[metadata]\nname = py\n"));
        let (_oracle_temp, _oracle_repo, oracle) = extracted(&now);
        let expected = oracle_edges(&oracle, "py/pkg/one.py");
        assert_ne!(
            targets(&expected),
            ["py/pkg/__init__.py"],
            "setup.cfg changes the base's answer"
        );
        assert_eq!(edges(&mut store, "py/pkg/one.py"), expected);
    }

    #[test]
    fn a_file_of_any_kind_appearing_alone_resolves_its_importer_as_a_base_would() {
        // LMF1 review: `a.ts` imports `./App.vue`; the agent writes `App.vue`
        // later, alone. Its appearing wakes the web analysis.
        let (_temp, repo, mut store) = extracted(PROJECT);
        let importer = "import { b } from './b';\nimport App from './App.vue';\n";
        fs::write(repo.join("web/src/a.ts"), importer).unwrap();
        apply(&mut store, &delta(&repo, &["web/src/a.ts"], false), 1).unwrap();
        assert!(targets(&edges(&mut store, "web/src/a.ts")).contains(&"?./App.vue".to_owned()));
        fs::write(repo.join("web/src/App.vue"), "<template></template>\n").unwrap();
        apply(&mut store, &delta(&repo, &["web/src/App.vue"], false), 2).unwrap();
        let mut now: Vec<(&str, &str)> = PROJECT
            .iter()
            .map(|(p, c)| (*p, if *p == "web/src/a.ts" { importer } else { *c }))
            .collect();
        now.push(("web/src/App.vue", "<template></template>\n"));
        let (_oracle_temp, _oracle_repo, oracle) = extracted(&now);
        let expected = oracle_edges(&oracle, "web/src/a.ts");
        assert!(targets(&expected).contains(&"web/src/App.vue".to_owned()));
        assert_eq!(edges(&mut store, "web/src/a.ts"), expected);
        // A change to its content alone wakes nothing (a Web panic would say).
        fs::write(repo.join("web/src/App.vue"), "<template>2</template>\n").unwrap();
        extract::PANICKING.with(|p| p.set(Some(extract::Language::Web)));
        let content = apply(&mut store, &delta(&repo, &["web/src/App.vue"], false), 3);
        extract::PANICKING.with(|p| p.set(None));
        assert!(content.unwrap().edge_notes.is_empty());
    }

    #[test]
    fn a_cargo_config_alone_wakes_rust_and_its_files_resolve_as_a_base_would() {
        let files: &[(&str, &str)] = &[
            (
                "Cargo.toml",
                "[package]\nname = \"app\"\nversion = \"0.1.0\"\nedition = \"2021\"\n",
            ),
            ("src/lib.rs", "mod model;\nuse crate::model::Model;\n"),
            ("src/model.rs", "pub struct Model;\n"),
        ];
        let (_temp, repo, mut store) = extracted(files);
        let changed = "mod model;\nuse crate::model::Model;\n// changed\n";
        fs::write(repo.join("src/lib.rs"), changed).unwrap();
        apply(&mut store, &delta(&repo, &["src/lib.rs"], false), 1).unwrap();
        let before = edges(&mut store, "src/lib.rs");
        let config = "[build]\ntarget-dir = \"out\"\n";
        fs::create_dir_all(repo.join(".cargo")).unwrap();
        fs::write(repo.join(".cargo/config.toml"), config).unwrap();
        apply(&mut store, &delta(&repo, &[".cargo/config.toml"], false), 2).unwrap();
        let mut now: Vec<(&str, &str)> = files
            .iter()
            .map(|(p, c)| (*p, if *p == "src/lib.rs" { changed } else { *c }))
            .collect();
        now.push((".cargo/config.toml", config));
        let (_oracle_temp, _oracle_repo, oracle) = extracted(&now);
        let expected = oracle_edges(&oracle, "src/lib.rs");
        assert_ne!(
            expected, before,
            "the configuration changes the base's answer"
        );
        assert_eq!(edges(&mut store, "src/lib.rs"), expected);
    }

    #[test]
    fn a_revert_removes_the_row_and_its_edges() {
        let (_temp, repo, mut store) = extracted(PROJECT);
        let original = fs::read(repo.join("web/src/a.ts")).unwrap();
        fs::write(repo.join("web/src/a.ts"), "import { c } from './c';\n").unwrap();
        apply(&mut store, &delta(&repo, &["web/src/a.ts"], false), 1).unwrap();
        assert_eq!(edges(&mut store, "web/src/a.ts").len(), 1);
        fs::write(repo.join("web/src/a.ts"), original).unwrap();
        apply(&mut store, &delta(&repo, &["web/src/a.ts"], false), 2).unwrap();
        assert!(overlay(&store).is_empty());
        assert!(edges(&mut store, "web/src/a.ts").is_empty());
        let count: i64 = store
            .conn
            .query_row("SELECT count(*) FROM overlay_edges", [], |r| r.get(0))
            .unwrap();
        assert_eq!(count, 0);
    }
}
