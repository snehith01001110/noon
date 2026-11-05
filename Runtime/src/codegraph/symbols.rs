//! LM10: the definitions of the base's files (`atlas_syntax::symbols`), made
//! again for a file only when its content or the extraction's version moved
//! since (`symbol_files`). The indexer child runs this pass after each base
//! as its own work, in batches with `between` before each (LM10a review: a
//! recycle or a newer order leaves it to go on, and the runtime sends it to
//! the next child until it says `symbols_done`). A task's changed files get
//! theirs in `overlay::apply`.
use super::base::Step;
use super::store::{FileStatus, Store, StoredFile, SymbolSource};
use crate::architecture::inventory::Parents;
use anyhow::{Context, Result};
use atlas_syntax::symbols::{definitions, Definitions, Language, Limit, MAX_BYTES, VERSION};
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::time::{Duration, Instant};

/// A batch ends after this many bytes read, or this long (deltas wait for at
/// most one), as well as after `base::BATCH` files.
const BATCH_BYTES: usize = 8 * 1024 * 1024;
const BATCH_TIME: Duration = Duration::from_millis(250);

/// The base's symbols brought up to date with `rows` (its files); how many
/// files were made, or None when `between` stopped.
///
/// A file of a language with symbols that isn't a regular file, or is over
/// `MAX_BYTES`, has none, limited. One whose content moved since its listing
/// is left for the next base.
pub(super) fn index(
    store: &mut Store,
    parents: &mut Parents<'_>,
    rows: &[StoredFile],
    between: &mut dyn FnMut(&mut Store) -> Step,
) -> Result<Option<usize>> {
    let sources = {
        let batch = store.base_batch()?;
        let sources = batch.symbol_sources()?;
        batch.commit()?;
        sources
    };
    let due: Vec<&StoredFile> = rows
        .iter()
        .filter(|(path, _, digest, _)| {
            Language::of(path).is_some()
                && sources
                    .get(path)
                    .is_none_or(|(d, v)| d != digest || v != VERSION)
        })
        .collect();
    let mut rest = due.iter().peekable();
    let mut made = 0;
    while rest.peek().is_some() {
        if let Step::Stop = between(store) {
            return Ok(None);
        }
        let started = Instant::now();
        let (mut files, mut bytes) = (0, 0);
        let mut batch = store.base_batch()?;
        while files < super::base::BATCH && bytes < BATCH_BYTES && started.elapsed() < BATCH_TIME {
            let Some((path, status, digest, size)) = rest.next() else {
                break;
            };
            files += 1;
            let Some(language) = Language::of(path) else {
                continue;
            };
            let found = match status {
                // Not extracted yet: made once it is.
                FileStatus::Pending => continue,
                FileStatus::Failed => Definitions::limited(Limit::Failed),
                FileStatus::Skipped if digest == "link" || digest == "other" => {
                    Definitions::limited(Limit::NotAFile)
                }
                FileStatus::Skipped => Definitions::limited(Limit::TooLarge),
                FileStatus::Extracted if *size as usize > MAX_BYTES => {
                    Definitions::limited(Limit::TooLarge)
                }
                FileStatus::Extracted => {
                    // Gone, or changed since it was listed: made at the next base.
                    let Some(content) = super::extract::read(parents, path, MAX_BYTES as i64)
                    else {
                        continue;
                    };
                    if super::extract::digest_of(&content) != *digest {
                        continue;
                    }
                    bytes += content.len();
                    definitions(language, &content)
                }
            };
            batch.set_symbols(path, digest, VERSION, &found)?;
            made += 1;
        }
        batch.commit()?;
    }
    Ok(Some(made))
}

/// LM10: what a task's changed file's symbols should be made from: its row's
/// digest (None: deleted), with this extraction's version.
pub(super) fn wanted(digest: Option<&str>) -> SymbolSource {
    SymbolSource {
        digest: digest.map(str::to_owned),
        version: VERSION.to_owned(),
        limited: None,
    }
}

/// Whether stored symbols came from `want` (its digest and version; what
/// limited them aside).
pub fn made_from(stored: Option<&SymbolSource>, want: &SymbolSource) -> bool {
    stored.is_some_and(|s| s.digest == want.digest && s.version == want.version)
}

/// A task's changed file's definitions, read from its worktree (`parents`),
/// for the content with `digest` (a regular file's; `link` or `other` has
/// none). None when it can't be read, or its content isn't that digest's
/// (it changed again: the next delta makes them).
pub(super) fn of_changed(
    parents: &mut Parents<'_>,
    path: &[u8],
    digest: &str,
    size: Option<i64>,
) -> Option<Definitions> {
    let language = Language::of(path)?;
    if !digest.starts_with("sha256:") {
        return Some(Definitions::limited(Limit::NotAFile));
    }
    if size.is_some_and(|size| size as usize > MAX_BYTES) {
        return Some(Definitions::limited(Limit::TooLarge));
    }
    let content = super::extract::read(parents, path, MAX_BYTES as i64)?;
    if super::extract::digest_of(&content) != digest {
        return None;
    }
    Some(definitions(language, &content))
}

/// The repository's root folder, open for `Parents`.
pub(super) fn open_root(root: &Path) -> Result<std::fs::File> {
    std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_CLOEXEC)
        .open(root)
        .context("the repository root is unavailable")
}
