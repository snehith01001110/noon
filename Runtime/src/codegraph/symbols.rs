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

/// LM10b: how a definition changed in a task's file against the base.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Change {
    Added,
    Modified,
    Removed,
}

impl Change {
    pub fn as_str(self) -> &'static str {
        match self {
            Change::Added => "added",
            Change::Modified => "modified",
            Change::Removed => "removed",
        }
    }
}

/// A file's changed definitions.
pub type FileChanges = Vec<(atlas_syntax::symbols::Symbol, Change)>;

/// LM10b: a task's changed definitions, by file in path order.
#[derive(Debug, Default)]
pub struct Changes {
    pub files: Vec<(Vec<u8>, FileChanges)>,
    /// Changed files whose symbols, the task's or the base's, aren't made for
    /// their content yet (never counted as all added or removed).
    pub pending: Vec<Vec<u8>>,
    /// Changed files whose symbols, on either side, a limit cut (over 1 MiB,
    /// past the time, past 5,000, failed): not compared.
    pub limited: Vec<(Vec<u8>, String)>,
    /// Stopped at the cap on changes.
    pub truncated: bool,
}

/// One file's changes from `base` to `mine`. Definitions are matched in two
/// passes (LM10b review): the same name, kind and text first (unchanged,
/// wherever they moved), then what is left by name and kind in order
/// (modified); the rest were added or removed. So a class added above
/// others with an `__init__` adds one `__init__`.
pub fn diff(
    base: Vec<atlas_syntax::symbols::Symbol>,
    mine: Vec<atlas_syntax::symbols::Symbol>,
) -> FileChanges {
    use std::collections::{HashMap, VecDeque};
    type Exact = (String, String, String);
    let key = |s: &atlas_syntax::symbols::Symbol| -> Exact {
        (s.name.clone(), s.kind.clone(), s.digest.clone())
    };
    let mut available: HashMap<Exact, usize> = HashMap::new();
    for symbol in &base {
        *available.entry(key(symbol)).or_default() += 1;
    }
    // First pass: the same name, kind and text, unchanged.
    let mut matched: HashMap<Exact, usize> = HashMap::new();
    let mut unmatched_mine = Vec::new();
    for symbol in mine {
        match available.get_mut(&key(&symbol)) {
            Some(n) if *n > 0 => {
                *n -= 1;
                *matched.entry(key(&symbol)).or_default() += 1;
            }
            _ => unmatched_mine.push(symbol),
        }
    }
    // The base's not matched, in line order, by name and kind.
    let mut left: HashMap<(String, String), VecDeque<atlas_syntax::symbols::Symbol>> =
        HashMap::new();
    for symbol in base {
        if let Some(n) = matched.get_mut(&key(&symbol)).filter(|n| **n > 0) {
            *n -= 1;
            continue;
        }
        left.entry((symbol.name.clone(), symbol.kind.clone()))
            .or_default()
            .push_back(symbol);
    }
    let mut changed: FileChanges = Vec::new();
    for symbol in unmatched_mine {
        let key = (symbol.name.clone(), symbol.kind.clone());
        match left.get_mut(&key).and_then(VecDeque::pop_front) {
            Some(_) => changed.push((symbol, Change::Modified)),
            None => changed.push((symbol, Change::Added)),
        }
    }
    let mut removed: Vec<atlas_syntax::symbols::Symbol> = left.into_values().flatten().collect();
    removed.sort_by(|a, b| (a.line, &a.name, &a.kind).cmp(&(b.line, &b.name, &b.kind)));
    // The task's (added, modified) by its lines, then the removed by the base's.
    changed.sort_by(|(a, _), (b, _)| (a.line, &a.name, &a.kind).cmp(&(b.line, &b.name, &b.kind)));
    changed.extend(removed.into_iter().map(|symbol| (symbol, Change::Removed)));
    changed
}

/// Whether a limit leaves a file's symbols incomparable: not a link's (a
/// link has none).
fn incomparable(source: &SymbolSource) -> Option<&str> {
    source
        .limited
        .as_deref()
        .filter(|limit| *limit != Limit::NotAFile.as_str())
}

/// LM10b: what `session` changed in its files' definitions against the base,
/// at most `max` changes (then `truncated`). A file the base holds is
/// compared with the base's symbols, whatever its row says (a stale `added`
/// row the new base holds); one it doesn't hold has none there.
pub fn changes(store: &Store, session: &str, max: usize) -> Result<Changes> {
    let paths = store
        .overlay_files(session, usize::MAX >> 1)?
        .into_iter()
        .map(|(path, _)| path);
    changes_in(store, session, paths, max)
}

/// CO6: `changes` in `paths` only (in path order), those of the task's
/// changed files another task shares.
pub fn changes_in(
    store: &Store,
    session: &str,
    paths: impl IntoIterator<Item = Vec<u8>>,
    max: usize,
) -> Result<Changes> {
    let mut out = Changes::default();
    let mut count = 0;
    for path in paths {
        if Language::of(&path).is_none() {
            continue;
        }
        let Some((_, digest)) = store.overlay_row(session, &path)? else {
            continue;
        };
        let mine = store.overlay_symbol_source(session, &path)?;
        if !made_from(mine.as_ref(), &wanted(digest.as_deref())) {
            out.pending.push(path);
            continue;
        }
        let base = match store.base_file(&path)? {
            None => None,
            Some((_, base_digest)) => {
                let source = store.symbol_source(&path)?;
                if !made_from(source.as_ref(), &wanted(Some(&base_digest))) {
                    out.pending.push(path);
                    continue;
                }
                source
            }
        };
        let limit = mine
            .as_ref()
            .and_then(incomparable)
            .or_else(|| base.as_ref().and_then(incomparable));
        if let Some(limit) = limit {
            out.limited.push((path, limit.to_owned()));
            continue;
        }
        let before = if base.is_some() {
            store.symbols_of(&path)?
        } else {
            Vec::new()
        };
        let after = store.overlay_symbols_of(session, &path)?;
        let mut changed = diff(before, after);
        if changed.is_empty() {
            continue;
        }
        if count + changed.len() > max {
            changed.truncate(max - count);
            out.truncated = true;
        }
        count += changed.len();
        if !changed.is_empty() {
            out.files.push((path, changed));
        }
        if out.truncated {
            break;
        }
    }
    Ok(out)
}

/// CO6: each definition's name within those enclosing it (`A.__init__`), by
/// their lines, for `symbols` (one file's, all of them).
pub fn qualified(symbols: &[atlas_syntax::symbols::Symbol]) -> Vec<String> {
    let mut order: Vec<usize> = (0..symbols.len()).collect();
    order.sort_by_key(|&i| (symbols[i].line, std::cmp::Reverse(symbols[i].end_line)));
    let mut names = vec![String::new(); symbols.len()];
    // The enclosing definitions, outermost first: (index, first, last line).
    let mut open: Vec<(usize, u32, u32)> = Vec::new();
    for i in order {
        let symbol = &symbols[i];
        while open.last().is_some_and(|&(_, first, last)| {
            last < symbol.end_line || (first, last) == (symbol.line, symbol.end_line)
        }) {
            open.pop();
        }
        names[i] = match open.last() {
            Some(&(outer, _, _)) => format!("{}.{}", names[outer], symbol.name),
            None => symbol.name.clone(),
        };
        open.push((i, symbol.line, symbol.end_line));
    }
    names
}
