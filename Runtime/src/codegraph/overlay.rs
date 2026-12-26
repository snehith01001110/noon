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
    /// Git didn't say which new files are ignored: none of them was written, and the task
    /// is to be listed again.
    pub unchecked: bool,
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
    // MP4 review: "there is none" (exit 1) isn't "Git couldn't say" (a busy computer), which
    // would hide what the task committed: that listing failed.
    let one = |args: &[&str]| -> Result<Option<String>> {
        let (none, out, _) = git.status_bytes(args, 4096)?;
        let out = String::from_utf8(out)?.trim_end().to_owned();
        Ok((!none && !out.is_empty()).then_some(out))
    };
    let commit = "HEAD^{commit}";
    let head = one(&["rev-parse", "--verify", "-q", "--end-of-options", commit])?;
    let merge_base = match &head {
        Some(head) if !base_head.is_empty() => {
            one(&["merge-base", "--end-of-options", head, base_head])?
        }
        _ => None,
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
            unchecked: false,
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
    let mut unchecked = false;
    let ignored = match ignored(&delta.worktree, &candidates) {
        Ok(ignored) => ignored,
        // Whether they're ignored is unknown, so none of them is written.
        Err(error) => {
            unchecked = true;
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
        unchecked,
        edge_notes,
        timings,
    })
}

#[cfg(test)]
mod tests;
