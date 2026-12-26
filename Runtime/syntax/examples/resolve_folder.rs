//! For the resolver suites (scripts/resolver_harness.py), never shipped: runs the
//! import resolvers, as the map runs them, over a folder and prints what they
//! found as JSON. Its paths come on standard input, each ended by a NUL.
use atlas_syntax::{
    common::identity, go_index, js_index, paths::area_key, python_index, rust_index, swift_index,
};
use serde_json::json;
use std::{
    collections::BTreeMap,
    ffi::OsStr,
    io::Read,
    os::unix::ffi::OsStrExt,
    path::Path,
    time::{Duration, Instant},
};

fn main() -> anyhow::Result<()> {
    let mut arguments = std::env::args_os().skip(1);
    let (Some(root), Some(project)) = (arguments.next(), arguments.next()) else {
        anyhow::bail!("usage: resolve_folder <folder> <project id> < paths");
    };
    let project = project.to_string_lossy().into_owned();
    let mut listed = Vec::new();
    std::io::stdin().read_to_end(&mut listed)?;
    let deadline = Instant::now() + Duration::from_secs(10);
    let mut web = js_index::Analyzer::new(deadline);
    let mut swift = swift_index::Analyzer::new(deadline);
    let mut python = python_index::Analyzer::new(deadline);
    let mut go = go_index::Analyzer::new(deadline);
    let mut rust = rust_index::Analyzer::new(deadline);
    let (mut files, mut membership) = (BTreeMap::new(), BTreeMap::new());
    for raw in listed.split(|b| *b == 0).filter(|raw| !raw.is_empty()) {
        let path = Path::new(&root).join(OsStr::from_bytes(raw));
        let metadata = path.symlink_metadata()?;
        let kind = if metadata.is_symlink() {
            "symlink"
        } else if metadata.is_dir() {
            "submodule"
        } else {
            "regular"
        };
        let source = (kind == "regular" && metadata.len() <= js_index::SOURCE_FILE_BYTES as u64)
            .then(|| std::fs::read(&path))
            .transpose()?;
        let (content, length) = (source.as_deref(), source.as_ref().map(Vec::len));
        // The content is its own fingerprint: equal contents share a parse.
        web.observe_cached(raw, kind, content.unwrap_or(raw), content, None, length)?;
        swift.observe(raw, kind, content, None, length)?;
        python.observe(raw, kind, content, None, length)?;
        go.observe(raw, kind, content, None, length)?;
        rust.observe(raw, kind, content, None, length)?;
        files.insert(raw.to_vec(), kind);
        membership.insert(raw.to_vec(), identity("dir", &project, &area_key(raw)));
    }
    let analyses = [
        web.finish_membership(&project, &files, &membership),
        swift.finish(&project, &files, &membership),
        python.finish(&project, &files, &membership),
        go.finish(&project, &files, &membership),
        rust.finish(&project, &files, &membership),
    ];
    let found: Vec<_> = analyses
        .iter()
        .map(|analysis| {
            json!({"coverage": analysis.coverage, "diagnostics": analysis.diagnostics,
                   "edges": analysis.edges, "evidence": analysis.evidence})
        })
        .collect();
    println!("{}", json!(found));
    Ok(())
}
