//! LM10: the definitions of the base's files (`atlas_syntax::symbols`), made
//! again for a file only when its content or the extraction's version moved
//! since (`symbol_files`), in batches with the build's `between` before each.
//! A task's changed files get theirs in `overlay::apply`.
use super::base::Step;
use super::store::{FileStatus, Store, StoredFile};
use crate::architecture::inventory::Parents;
use anyhow::Result;
use atlas_syntax::symbols::{definitions, Language, MAX_BYTES, VERSION};

/// The base's symbols brought up to date with `rows` (its files); how many
/// files were read, or None when `between` stopped the build.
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
        .filter(|(path, status, digest, size)| {
            *status == FileStatus::Extracted
                && *size as usize <= MAX_BYTES
                && Language::of(path).is_some()
                && sources
                    .get(path)
                    .is_none_or(|(d, v)| d != digest || v != VERSION)
        })
        .collect();
    for chunk in due.chunks(super::base::BATCH) {
        if let Step::Stop = between(store) {
            return Ok(None);
        }
        let mut batch = store.base_batch()?;
        for (path, _, digest, _) in chunk {
            let Some(language) = Language::of(path) else {
                continue;
            };
            // Gone or changed since it was listed: made at the next build.
            let Some(content) = super::extract::read(parents, path, MAX_BYTES as i64) else {
                continue;
            };
            let found = definitions(language, &content);
            batch.set_symbols(path, digest, VERSION, &found)?;
        }
        batch.commit()?;
    }
    Ok(Some(due.len()))
}

/// A task's changed file's definitions, read from its worktree (`parents`);
/// None for a file without symbols' language or that can't be read.
pub(super) fn of_changed(
    parents: &mut Parents<'_>,
    path: &[u8],
) -> Option<Vec<atlas_syntax::symbols::Symbol>> {
    let language = Language::of(path)?;
    let content = super::extract::read(parents, path, MAX_BYTES as i64)?;
    Some(definitions(language, &content))
}
