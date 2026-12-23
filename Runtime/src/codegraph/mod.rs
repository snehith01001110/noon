//! The code graph (map platform plan, Phase 1): one SQLite database per
//! project holding the repository's files, folders and file-to-file edges (the
//! base, following the project checkout's HEAD), and each task's in-progress
//! changes from its own worktree (the overlays). LM1 is the store; the indexer
//! child that fills it (LM2), extraction (LM3) and deltas (LM5) build on it.

// Until the indexer (LM2) and extraction (LM3) use it, parts of the store
// (some statuses, calls, parsing) have no caller yet.
#![allow(dead_code)]

pub mod base;
pub mod communities;
pub mod coordination;
pub mod depends;
pub mod export;
pub mod extract;
pub mod facts;
pub mod find;
pub mod ids;
pub mod index_main;
pub mod indexer;
mod languages;
pub mod live;
pub mod merge_touch;
pub mod overlay;
pub mod query;
pub mod store;
pub mod symbols;
#[cfg(test)]
mod tests;

/// `atlas-runtime codegraph export --canonical <database>`: the canonical
/// dump of a code graph database, for tests and diagnosis. Read-only.
pub fn cli() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(2).collect();
    let dump = command(&args)?;
    use std::io::Write;
    std::io::stdout().write_all(dump.as_bytes())?;
    Ok(())
}

/// What `cli` prints for `args` (after `codegraph`).
fn command(args: &[String]) -> anyhow::Result<String> {
    match args
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        ["export", "--canonical", path] => {
            export::canonical(&store::Store::open_read_only(std::path::Path::new(path))?)
        }
        _ => anyhow::bail!("usage: atlas-runtime codegraph export --canonical DATABASE"),
    }
}
