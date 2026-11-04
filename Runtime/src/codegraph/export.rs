//! LM1: the canonical text dump of a code graph. One record per line, in a
//! fixed order (meta, notes, folders, files with their edges, sessions with
//! their overlays and edges), each kind sorted by its raw bytes, so the same
//! content gives the same dump however and in whatever order it was written.
//! Times, revisions and staleness are left out: they say when, not what.
//!
//! Paths are shown with a leading `/` (the root is `/`); bytes outside
//! printable ASCII, and `%`, are `%XX`. Absent optional fields are omitted.

use super::store::Store;
use anyhow::Result;
use std::fmt::Write;

/// `bytes` with `%` and anything outside `!`..=`~` as `%XX`.
fn escape(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len());
    for &b in bytes {
        if (0x21..=0x7e).contains(&b) && b != b'%' {
            out.push(b as char);
        } else {
            let _ = write!(out, "%{b:02X}");
        }
    }
    out
}

fn path(bytes: &[u8]) -> String {
    format!("/{}", escape(bytes))
}

/// ` key=value` when present.
fn field(out: &mut String, key: &str, value: Option<String>) {
    if let Some(value) = value {
        let _ = write!(out, " {key}={value}");
    }
}

fn text(value: Option<String>) -> Option<String> {
    value.map(|v| escape(v.as_bytes()))
}

fn edge_line(
    out: &mut String,
    head: &str,
    row: &rusqlite::Row<'_>,
    first: usize,
) -> rusqlite::Result<()> {
    let target: Option<Vec<u8>> = row.get(first)?;
    let specifier: Option<String> = row.get(first + 1)?;
    let _ = write!(
        out,
        "{head} {} {}",
        row.get::<_, String>(first + 2)?,
        match (target, specifier) {
            (Some(target), _) => path(&target),
            (None, specifier) => format!("?{}", escape(specifier.unwrap_or_default().as_bytes())),
        }
    );
    let _ = write!(out, " count={}", row.get::<_, i64>(first + 3)?);
    field(out, "confidence", Some(row.get(first + 4)?));
    field(out, "resolver", text(Some(row.get(first + 5)?)));
    field(out, "reason", text(row.get(first + 6)?));
    field(
        out,
        "line",
        row.get::<_, Option<i64>>(first + 7)?.map(|l| l.to_string()),
    );
    out.push('\n');
    Ok(())
}

/// The canonical dump.
pub fn canonical(store: &Store) -> Result<String> {
    let conn = &store.conn;
    // One snapshot: every statement reads the same committed state.
    let snapshot = conn.unchecked_transaction()?;
    let mut out = String::from("noon.codegraph canonical v1\n");
    if let Some(meta) = store.meta()? {
        let b = &meta.base;
        let _ = writeln!(
            out,
            "meta extractor={} generation={} head={} index={} publication={} status={} files={} edges={}",
            escape(b.extractor.as_bytes()),
            b.generation,
            escape(b.head.as_bytes()),
            escape(b.index_sha256.as_bytes()),
            escape(b.publication_id.as_bytes()),
            meta.status.as_str(),
            meta.files,
            meta.edges
        );
        for note in &meta.notes {
            let _ = writeln!(
                out,
                "note {} {}",
                escape(note.code.as_bytes()),
                escape(note.message.as_bytes())
            );
        }
    }
    let mut folders = conn.prepare(
        "SELECT f.path, p.path FROM folders f LEFT JOIN folders p ON p.id = f.parent ORDER BY f.path",
    )?;
    let mut rows = folders.query([])?;
    while let Some(row) = rows.next()? {
        let _ = write!(out, "folder {}", path(&row.get::<_, Vec<u8>>(0)?));
        field(
            &mut out,
            "parent",
            row.get::<_, Option<Vec<u8>>>(1)?.map(|p| path(&p)),
        );
        out.push('\n');
    }
    let mut files = conn.prepare(
        "SELECT f.path, f.file_id, d.path, f.owner, f.language, f.size, f.lines, f.digest,
                f.flags, f.status
         FROM files f JOIN folders d ON d.id = f.folder ORDER BY f.path",
    )?;
    let mut edges = conn.prepare(
        "SELECT target, specifier, kind, count, confidence, resolver, reason, line
         FROM file_edges WHERE source = (SELECT id FROM files WHERE path = ?1)
         ORDER BY kind, target, specifier",
    )?;
    let mut rows = files.query([])?;
    while let Some(row) = rows.next()? {
        let file: Vec<u8> = row.get(0)?;
        let _ = write!(out, "file {} id={}", path(&file), row.get::<_, String>(1)?);
        field(&mut out, "folder", Some(path(&row.get::<_, Vec<u8>>(2)?)));
        field(&mut out, "owner", text(row.get(3)?));
        field(&mut out, "language", text(row.get(4)?));
        field(&mut out, "size", Some(row.get::<_, i64>(5)?.to_string()));
        field(
            &mut out,
            "lines",
            row.get::<_, Option<i64>>(6)?.map(|l| l.to_string()),
        );
        field(&mut out, "digest", text(Some(row.get(7)?)));
        field(&mut out, "flags", Some(row.get::<_, i64>(8)?.to_string()));
        field(&mut out, "status", Some(row.get(9)?));
        out.push('\n');
        let head = format!("edge {}", path(&file));
        let mut edge_rows = edges.query([&file])?;
        while let Some(edge) = edge_rows.next()? {
            edge_line(&mut out, &head, edge, 0)?;
        }
    }
    let mut sessions = conn.prepare(
        "SELECT session, worktree, head, merge_base, live, tracking_limited, overlay_digest
         FROM overlay_sessions ORDER BY session",
    )?;
    let mut overlays = conn.prepare(
        "SELECT path, status, base_digest, digest, size, language
         FROM overlays WHERE session = ?1 ORDER BY path",
    )?;
    let mut overlay_edges = conn.prepare(
        "SELECT target, specifier, kind, count, confidence, resolver, reason, line
         FROM overlay_edges WHERE session = ?1 AND source = ?2
         ORDER BY kind, target, specifier",
    )?;
    let mut rows = sessions.query([])?;
    while let Some(row) = rows.next()? {
        let session: String = row.get(0)?;
        let _ = write!(
            out,
            "session {} worktree={}",
            escape(session.as_bytes()),
            path(&row.get::<_, Vec<u8>>(1)?)
        );
        field(&mut out, "head", text(row.get(2)?));
        field(&mut out, "base", text(row.get(3)?));
        field(&mut out, "live", Some(row.get::<_, bool>(4)?.to_string()));
        field(
            &mut out,
            "limited",
            Some(row.get::<_, bool>(5)?.to_string()),
        );
        field(&mut out, "digest", Some(row.get(6)?));
        out.push('\n');
        let mut overlay_rows = overlays.query([&session])?;
        while let Some(overlay) = overlay_rows.next()? {
            let file: Vec<u8> = overlay.get(0)?;
            let _ = write!(
                out,
                "overlay {} {} {}",
                escape(session.as_bytes()),
                path(&file),
                overlay.get::<_, String>(1)?
            );
            field(&mut out, "base", text(overlay.get(2)?));
            field(&mut out, "digest", text(overlay.get(3)?));
            field(
                &mut out,
                "size",
                overlay.get::<_, Option<i64>>(4)?.map(|s| s.to_string()),
            );
            field(&mut out, "language", text(overlay.get(5)?));
            out.push('\n');
            let head = format!("oedge {} {}", escape(session.as_bytes()), path(&file));
            let mut edge_rows = overlay_edges.query(rusqlite::params![session, file])?;
            while let Some(edge) = edge_rows.next()? {
                edge_line(&mut out, &head, edge, 0)?;
            }
        }
    }
    snapshot.finish()?;
    Ok(out)
}
